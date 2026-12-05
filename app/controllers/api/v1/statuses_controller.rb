# frozen_string_literal: true

module Api
  module V1
    class StatusesController < Api::BaseController # rubocop:disable Metrics/ClassLength
      include StatusSerializationHelper
      include ApiPagination
      include StatusActions
      include ScheduledStatusHandling
      include StatusContextBuilder
      include StatusEditHandler
      include StatusCreationHandler
      include StatusParamsHandler

      # 同期リプライバックフィルの時間予算(スレッド表示の許容追加レイテンシ)
      REPLIES_QUICK_BUDGET_SECONDS = 2.5

      # 必要なスコープはMastodonの Api::V1::StatusesController と Api::V1::Statuses 以下の各コントローラと同じ
      before_action -> { authorize_if_got_token! :read, :'read:statuses' }, only: %i[show context history]
      before_action -> { authorize_if_got_token! :read, :'read:accounts' }, only: %i[reblogged_by favourited_by]
      before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: %i[source quoted_by quotes]
      before_action -> { doorkeeper_authorize! :write, :'write:statuses' },
                    only: %i[create update destroy reblog unreblog quote revoke_quote interaction_policy]
      before_action -> { doorkeeper_authorize! :write, :'write:favourites' }, only: %i[favourite unfavourite]
      before_action -> { doorkeeper_authorize! :write, :'write:bookmarks' }, only: %i[bookmark unbookmark]
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: %i[pin unpin]
      before_action -> { doorkeeper_authorize! :write, :'write:mutes' }, only: %i[mute unmute]
      after_action :insert_pagination_headers, only: %i[reblogged_by favourited_by]
      before_action :set_status, except: [:create]
      before_action :check_status_visibility, only: %i[show context history reblogged_by favourited_by quoted_by quotes]

      # GET /api/v1/statuses/:id
      def show
        render json: serialized_status(@status)
      end

      # GET /api/v1/statuses/:id/context
      def context
        # リモート投稿のスレッドは返信が届いていないことが多い。
        # まず時間予算内の同期クイックパスで数件を即時取得し(開いた瞬間に見える)、
        # 取り切れなかった分は非同期ジョブが完全化する(次回表示から反映)
        quick_backfill_replies(@status)
        enqueue_replies_backfill(@status)

        ancestors = build_ancestors(@status)
        descendants = build_descendants(@status)

        # 関連データを一括プリロード
        all_statuses = ancestors + descendants
        preload_all_status_data(all_statuses)

        render json: {
          ancestors: ancestors.map { |status| serialized_status(status) },
          descendants: descendants.map { |status| serialized_status(status) }
        }
      end

      # POST /api/v1/statuses
      def create
        return render_authentication_required unless current_user

        # Mastodon 4.5公式の引用パラメータ(予約投稿でも同じ)。既存のQuotePost機構にマッピングする
        if params[:quoted_status_id].present?
          @quoted_status = ActivityPubObject.find_by(id: params[:quoted_status_id])
          return render_not_found('Status') unless @quoted_status&.visible_to?(current_user)
          return render_validation_failed('You are not allowed to quote this post') unless QuotePolicy.new(@quoted_status).allows?(current_user)
        end

        # 予約投稿の処理
        return create_scheduled_status if params[:scheduled_at].present?

        @status = build_status_object
        attach_media_to_status if @media_ids&.any?

        # 投票パラメータがある場合は先に作成
        if poll_params.present?
          # 一時的に投票データを保存
          @poll_data = poll_params
        end

        retries = 0
        success = false
        # idは先に決めておく。ロックで巻き戻して保存し直すときも同じidになるので、1回目の保存で
        # idから作ったap_id・会話のid・Createが指すidと食い違わない(ap_idはモデルがidから作る)
        @status.id ||= Letter::Snowflake.generate
        begin
          ActiveRecord::Base.transaction do
            unless @status.save
              render_validation_error(@status)
              raise ActiveRecord::Rollback
            end

            # 公式引用パラメータで指定された引用関係を記録
            QuotePost.record!(@status, @quoted_status) if @quoted_status

            # 投票を作成（ステータス保存後）
            if @poll_data.present?
              poll = create_poll_for_status_with_data(@poll_data)
              raise ActiveRecord::Rollback unless poll
            end

            handle_direct_message_conversation if @status.visibility == 'direct'

            success = true
          end
        rescue ActiveRecord::StatementInvalid => e
          raise unless e.message.include?('database is locked') && retries < 3

          retries += 1
          sleep(0.5 * retries)
          retry
        end

        return unless success

        HomeFeedManager.add_status(@status)
        render json: serialized_status(@status), status: :created
      end

      # POST /api/v1/statuses/:id/favourite
      # お気に入り済みなら、Likeを作り直したり送り直したりせず、今の状態を返す(Mastodonと同じ)
      def favourite
        return render_authentication_required unless current_user

        unless current_user.favourites.exists?(object: @status)
          favourite = current_user.favourites.create(object: @status)
          return render_operation_failed('Favourite') unless favourite.persisted?

          create_like_activity(@status)
        end

        render json: serialized_status(@status.reload)
      rescue ActiveRecord::RecordNotUnique
        render json: serialized_status(@status.reload)
      end

      # POST /api/v1/statuses/:id/unfavourite
      def unfavourite
        return render_authentication_required unless current_user

        favourite = current_user.favourites.find_by(object: @status)

        if favourite
          create_undo_like_activity(@status, favourite)
          favourite.destroy
        end

        render json: serialized_status(@status.reload)
      end

      # POST /api/v1/statuses/:id/reblog
      def reblog
        return render_authentication_required unless current_user
        return render_not_found('Status') unless @status.visible_to?(current_user)
        return render json: { error: 'This action is not allowed' }, status: :forbidden unless @status.boostable_by?(current_user)

        # ブースト済みなら、Announceを作り直したり送り直したりしない(Mastodonと同じ)
        reblog = current_user.reblogs.find_by(object: @status)
        unless reblog
          reblog = current_user.reblogs.create(object: @status)
          return render_operation_failed('Reblog') unless reblog.persisted?

          HomeFeedManager.add_reblog(reblog)
          create_announce_activity(@status)
        end

        render json: serialized_reblog(reblog)
      rescue ActiveRecord::RecordNotUnique
        render json: serialized_reblog(current_user.reblogs.find_by!(object: @status))
      end

      # GET /api/v1/statuses/:id/reblogged_by
      def reblogged_by
        reblogs = @status.reblogs.includes(:actor).limit(limit_param)
        accounts = reblogs.map(&:actor)

        # リモート投稿でローカルにデータがない場合、リモートから取得
        accounts = fetch_remote_interaction_actors(@status, 'shares') if accounts.empty? && !@status.local?

        @paginated_items = accounts
        render json: accounts.map { |account| serialized_account(account) }
      end

      # GET /api/v1/statuses/:id/favourited_by
      def favourited_by
        favourites = @status.favourites.includes(:actor).limit(limit_param)
        accounts = favourites.map(&:actor)

        # リモート投稿でローカルにデータがない場合、リモートから取得
        accounts = fetch_remote_interaction_actors(@status, 'likes') if accounts.empty? && !@status.local?

        @paginated_items = accounts
        render json: accounts.map { |account| serialized_account(account) }
      end

      # POST /api/v1/statuses/:id/quote
      # 独自エンドポイント。POST /api/v1/statusesにquoted_status_idを付けたのと同じ
      def quote
        params[:quoted_status_id] = @status.id.to_s
        create
      end

      # PUT /api/v1/statuses/:id/interaction_policy
      def interaction_policy
        return render_authentication_required unless current_user
        return render_not_authorized unless @status.actor == current_user

        @status.update!(quote_policy: QuotePolicy.setting_for(@status.visibility, params[:quote_approval_policy]))
        @status.redistribute!
        render json: serialized_status(@status)
      end

      # POST /api/v1/statuses/:id/quotes/:quoting_status_id/revoke
      # 自分の投稿への引用を取り消す。引用していた投稿を返す
      def revoke_quote
        return render_authentication_required unless current_user
        return render_not_authorized unless @status.actor == current_user

        quote_post = @status.quotes_of_this.find_by(object_id: params[:quoting_status_id])
        return render_not_found('Quote') unless quote_post

        quoting = quote_post.object
        quote_post.revoke!
        render json: serialized_status(quoting.reload)
      end

      # GET /api/v1/statuses/:id/quoted_by
      def quoted_by
        limit = [params.fetch(:limit, 40).to_i, 80].min
        quotes = @status.quotes_of_this.includes(:actor, :object).limit(limit)

        # 引用したアクターを返す
        accounts = quotes.map(&:actor).uniq
        render json: accounts.map { |account| serialized_account(account) }
      end

      # GET /api/v1/statuses/:id/quotes (Mastodon 4.5公式: この投稿を引用した投稿一覧)
      def quotes
        limit = [params.fetch(:limit, 40).to_i, 80].min
        quoting_statuses = @status.quotes_of_this.recent
                                  .includes(object: [:actor, :media_attachments, :tags, :poll, { mentions: :actor }])
                                  .limit(limit)
                                  .filter_map(&:object)

        preload_all_status_data(quoting_statuses)
        render json: quoting_statuses.map { |s| serialized_status(s) }
      end

      # POST /api/v1/statuses/:id/unreblog
      def unreblog
        return render_authentication_required unless current_user

        reblog = current_user.reblogs.find_by(object: @status)

        if reblog
          create_undo_announce_activity(@status, reblog)
          reblog.destroy
        end

        render json: serialized_status(@status.reload)
      end

      # POST /api/v1/statuses/:id/pin
      def pin
        return render_authentication_required unless current_user
        return render_insufficient_permission('pin your own statuses') unless @status.actor == current_user
        # Mastodonと同じく、DMは固定できない(フォロワー限定は固定できる)
        return render_validation_error('Validation failed: Direct messages cannot be pinned') if @status.direct?

        ActiveRecord::Base.transaction do
          # Mastodonの制限: 最大5個まで（トランザクション内でアトミックにチェック）
          return render_limit_exceeded('pinned') if current_user.pinned_statuses.count >= 5

          pinned_status = current_user.pinned_statuses.find_or_create_by(object: @status)

          if pinned_status.persisted?
            render json: serialized_status(@status)
          else
            render_operation_failed('Pin status')
          end
        end
      rescue ActiveRecord::RecordNotUnique
        render json: serialized_status(@status)
      end

      # POST /api/v1/statuses/:id/unpin
      def unpin
        return render_authentication_required unless current_user

        pinned_status = current_user.pinned_statuses.find_by(object: @status)
        pinned_status&.destroy

        render json: serialized_status(@status)
      end

      # POST /api/v1/statuses/:id/bookmark
      def bookmark
        return render_authentication_required unless current_user

        bookmark = current_user.bookmarks.find_or_create_by(object: @status)

        if bookmark.persisted?
          render json: serialized_status(@status)
        else
          render_operation_failed('Bookmark')
        end
      rescue ActiveRecord::RecordNotUnique
        render json: serialized_status(@status)
      end

      # POST /api/v1/statuses/:id/unbookmark
      def unbookmark
        return render_authentication_required unless current_user

        bookmark = current_user.bookmarks.find_by(object: @status)
        bookmark&.destroy

        render json: serialized_status(@status)
      end

      # POST /api/v1/statuses/:id/mute
      def mute
        return render_authentication_required unless current_user

        # 会話ミュートはステータスのmutedフラグとして扱う
        # conversation_mutes テーブルがない場合はステータスレベルで管理
        @status_mutes ||= {}
        render json: serialized_status(@status).merge(muted: true)
      end

      # POST /api/v1/statuses/:id/unmute
      def unmute
        return render_authentication_required unless current_user

        render json: serialized_status(@status).merge(muted: false)
      end

      # PUT /api/v1/statuses/:id
      def update
        return render_authentication_required unless current_user
        return render_not_authorized unless @status.actor == current_user

        edit_params = build_edit_params

        if @status.perform_edit!(edit_params)
          # メンションやタグの再処理
          process_mentions_and_tags_for_edit(edit_params) if edit_params[:content]

          render json: serialized_status(@status)
        else
          render_validation_error(@status)
        end
      end

      # GET /api/v1/statuses/:id/history
      def history
        edits = @status.status_edits.order(:created_at) # 古いものから新しい順

        # 編集履歴が空の場合は現在の状態のみ
        if edits.empty?
          render json: [build_current_version]
          return
        end

        # Mastodon API仕様: 編集履歴は時系列順
        # 各StatusEditレコードは編集前の状態を保存している
        # つまり: Edit0=オリジナル, Edit1=1回目編集前, Edit2=2回目編集前...
        # 表示順序: オリジナル → 1回目編集後 → 2回目編集後 → ... → 現在

        versions = []

        # 編集レコードから各時点の状態を構築
        edits.each_with_index do |edit, index|
          edit_version = build_edit_version(edit)

          # 最初の編集レコード = オリジナル投稿
          edit_version[:created_at] = if index.zero?
                                        @status.published_at.iso8601
                                      else
                                        # 前の編集レコードの作成時刻 = この状態が存在していた時刻
                                        edits[index - 1].created_at.iso8601
                                      end

          versions << edit_version
        end

        # 最後に現在の状態を追加
        current_version = build_current_version
        current_version[:created_at] = edits.last.created_at.iso8601
        versions << current_version

        render json: versions
      end

      # GET /api/v1/statuses/:id/source
      def source
        return render_authentication_required unless current_user
        return render_not_authorized unless @status.actor == current_user

        render json: {
          id: @status.id.to_s,
          text: html_to_source_text(@status.content || ''),
          spoiler_text: @status.summary || ''
        }
      end

      # DELETE /api/v1/statuses/:id
      def destroy
        return render_authentication_required unless current_user
        return render_not_authorized unless @status.actor == current_user

        # 応答は消す前に作る。削除して下書きに戻すクライアントのために、元の文(text)を添え、
        # 添付は投稿から外すだけで残す(Mastodonと同じ)。delete_mediaが真なら添付も消す。
        # 残した添付は、使われなければCacheCleanupJobが片付ける
        json = serialized_status(@status).merge(text: html_to_source_text(@status.content || ''))

        # 投稿を消せなかったときは、添付の切り離しも巻き戻す
        destroyed = false
        ActiveRecord::Base.transaction do
          unless ActiveModel::Type::Boolean.new.cast(params[:delete_media])
            @status.media_attachments.update_all(object_id: nil, updated_at: Time.current)
            @status.media_attachments.reset
          end
          destroyed = @status.destroy.present?
          raise ActiveRecord::Rollback unless destroyed
        end
        return render_validation_error(@status) unless destroyed

        render json: json
      end

      private

      # ブーストへの応答は、Mastodonと同じく、元の投稿を reblog に入れたブーストそのもの。
      # 件数は操作の後の値にする
      def serialized_reblog(reblog)
        original = serialized_status(@status.reload)
        original.merge(id: reblog.timeline_id, created_at: reblog.created_at.iso8601, account: serialized_account(reblog.actor),
                       reblog: original, content: '', spoiler_text: '', media_attachments: [], mentions: [], tags: [],
                       emojis: [], poll: nil, card: nil, in_reply_to_id: nil, in_reply_to_account_id: nil)
      end

      # HTML contentを編集用のプレーンテキストに変換
      def html_to_source_text(html)
        return '' if html.blank?

        text = html.dup

        # メンションリンクを@user@domain形式に復元
        local_domain = Rails.application.config.activitypub.domain
        text.gsub!(/<a\s[^>]*class="[^"]*mention[^"]*"[^>]*href="([^"]*)"[^>]*>.*?<span[^>]*>@(\w[^<]*)<\/span>.*?<\/a>/i) do
          href = ::Regexp.last_match(1)
          username = ::Regexp.last_match(2)
          domain = begin
            URI.parse(href).host
          rescue URI::InvalidURIError
            nil
          end
          if domain && domain != local_domain
            "@#{username}@#{domain}"
          else
            "@#{username}"
          end
        end

        # URLリンクをURL文字列に復元
        text.gsub!(/<a\s[^>]*href="([^"]*)"[^>]*>[^<]*<\/a>/i, '\1')

        # <br>を改行に変換
        text.gsub!(/<br\s*\/?>/, "\n")

        # 段落区切りを改行に変換
        text.gsub!(/<\/p>\s*<p[^>]*>/, "\n\n")

        # 残りのHTMLタグを除去
        text.gsub!(/<[^>]+>/, '')

        # HTMLエンティティをデコード
        CGI.unescapeHTML(text).strip
      end

      def build_status_object
        current_user.objects.build(status_creation_params)
      end

      def status_creation_params
        # 引用関係はobjectsのカラムではなくQuotePostレコードが保持する
        creation_params = status_params
        creation_params.merge(
          object_type: 'Note',
          published_at: Time.current,
          local: true,
          quote_policy: QuotePolicy.setting_for(creation_params['visibility'], requested_quote_policy)
        )
      end

      # 指定がなければユーザの既定の設定
      def requested_quote_policy
        params[:quote_approval_policy].presence || current_user.setting('posting:default:quote_policy')
      end

      def attach_media_to_status
        media_attachments = current_user.media_attachments.where(
          id: @media_ids,
          object_id: nil,
          processed: true
        )
        @status.media_attachments = media_attachments
        # 載せる順は、クライアントが指定した順(MastodonのPostStatusServiceと同じ)
        @status.ordered_media_attachment_ids = @media_ids.map(&:to_i) & media_attachments.map(&:id)
      end

      def set_status
        @status = ActivityPubObject.where(object_type: %w[Note Question])
                                   .includes(:actor, :media_attachments, :tags, :poll, mentions: :actor)
                                   .find(params[:id])
      end

      # スレッド表示のリクエスト内で実行する同期バックフィル(時間予算つき)。
      # 5分スロットルで連打を防ぎつつ、開いた瞬間に数件の返信が見えるようにする
      def quick_backfill_replies(status)
        return if status.local?
        return unless Rails.cache.write("replies_quick:#{status.id}", true, expires_in: 5.minutes, unless_exist: true)

        BackfillRepliesJob.new.quick_pass(status, deadline: Time.current + REPLIES_QUICK_BUDGET_SECONDS)
      rescue StandardError => e
        Rails.logger.debug { "Quick replies backfill skipped for #{status.id}: #{e.message}" }
      end

      # リモート投稿のスレッドバックフィルを予約する(6時間デデュプ)。
      # unless_existで原子的に判定し、同一スレッドへの多重フェッチを防ぐ
      def enqueue_replies_backfill(status)
        return if status.local?
        return unless Rails.cache.write("replies_backfill:#{status.id}", true, expires_in: 6.hours, unless_exist: true)

        BackfillRepliesJob.perform_later(status.id)
      rescue StandardError => e
        Rails.logger.debug { "Replies backfill enqueue skipped for #{status.id}: #{e.message}" }
      end

      def check_status_visibility
        render_not_found unless @status.visible_to?(current_user)
      end

      def handle_direct_message_conversation
        return unless @status.visibility == 'direct'

        # DMの場合はメンションされたアクターを参加者として追加
        mentioned_actors = @status.mentioned_actors.to_a
        participants = [current_user] + mentioned_actors

        # 会話を作成または取得
        conversation = Conversation.find_or_create_for_actors(participants)

        # ステータスを会話に関連付け
        @status.update!(conversation: conversation)

        # 会話の最新ステータスを更新
        conversation.update_last_status!(@status)
      end

      # リモート投稿のlikes/sharesコレクションからアクターを取得
      def fetch_remote_interaction_actors(status, collection_type)
        collection_url = "#{status.ap_id}/#{collection_type}"
        collection_data = ActivityPubHttpClient.fetch_object(collection_url)
        return [] unless collection_data

        # コレクションの件数でカウンタを更新
        update_counter_from_collection(status, collection_type, collection_data)

        actor_uris = extract_collection_items(collection_data)
        return [] if actor_uris.empty?

        # 既知のアクターをDBから取得、なければフェッチ
        actor_uris.take(limit_param).filter_map do |uri|
          Actor.find_by(ap_id: uri) || fetch_and_create_actor(uri)
        end
      rescue StandardError => e
        Rails.logger.warn "Failed to fetch remote #{collection_type} for #{status.ap_id}: #{e.message}"
        []
      end

      def update_counter_from_collection(status, collection_type, collection_data)
        total = collection_data['totalItems']
        return unless total.is_a?(Integer) && total >= 0

        case collection_type
        when 'likes'
          status.update_column(:favourites_count, total)
        when 'shares'
          status.update_column(:reblogs_count, total)
        end
      end

      def extract_collection_items(collection_data)
        collection_data['orderedItems'] || collection_data['items'] || collection_data['first']&.then do |first|
          first.is_a?(Hash) ? (first['orderedItems'] || first['items'] || []) : []
        end || []
      end

      def fetch_and_create_actor(uri)
        ActorFetcher.new.fetch_and_create(uri)
      rescue StandardError
        nil
      end
    end
  end
end
