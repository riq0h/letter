# frozen_string_literal: true

module Api
  module V1
    class StatusesController < Api::BaseController # rubocop:disable Metrics/ClassLength
      include StatusSerializationHelper
      include ApiPagination
      include StatusActions
      include ScheduledStatusHandling
      include StatusEditHandler
      include StatusParamsHandler
      include StatusIdempotency

      # 同期リプライバックフィルの時間予算(スレッド表示の許容追加レイテンシ)
      REPLIES_QUICK_BUDGET_SECONDS = 2.5
      # GET /api/v1/statuses?id[]=… で一度に指定できる数。Mastodonは20件。その2倍
      MAX_STATUS_IDS = 40

      # 必要なスコープはMastodonの Api::V1::StatusesController と Api::V1::Statuses 以下の各コントローラと同じ
      before_action -> { authorize_if_got_token! :read, :'read:statuses' }, only: %i[index show context history]
      before_action -> { authorize_if_got_token! :read, :'read:accounts' }, only: %i[reblogged_by favourited_by]
      before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: %i[source quoted_by quotes]
      before_action -> { doorkeeper_authorize! :write, :'write:statuses' },
                    only: %i[create update destroy reblog unreblog quote revoke_quote interaction_policy]
      before_action -> { doorkeeper_authorize! :write, :'write:favourites' }, only: %i[favourite unfavourite]
      before_action -> { doorkeeper_authorize! :write, :'write:bookmarks' }, only: %i[bookmark unbookmark]
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: %i[pin unpin]
      before_action -> { doorkeeper_authorize! :write, :'write:mutes' }, only: %i[mute unmute]
      after_action :insert_pagination_headers, only: %i[reblogged_by favourited_by quotes]
      before_action :set_status, except: %i[index create]
      before_action :check_status_visibility, only: %i[show context history reblogged_by favourited_by quoted_by quotes]
      around_action :with_status_idempotency, only: [:create]

      # GET /api/v1/statuses?id[]=…
      # 指定した投稿のうち、見られるものを指定した順に返す(Mastodon 4.3以降。Api::V1::StatusesController#index と同じ)
      def index
        ids = Array(params[:id]).map(&:to_s).uniq
        return render_validation_failed("Validation failed: You can request at most #{MAX_STATUS_IDS} statuses") if ids.size > MAX_STATUS_IDS

        found = ActivityPubObject.where(id: ids, object_type: %w[Note Question])
                                 .includes(:actor, :media_attachments, :tags, :poll, mentions: :actor).index_by(&:id)
        statuses = ids.filter_map { |id| found[id] }.select { |status| status.visible_to?(current_user) }

        preload_all_status_data(statuses)
        render json: statuses.map { |status| serialized_status(status) }
      end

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

        thread = StatusContextQuery.new(@status, current_user)
        ancestors = reject_hidden_statuses(thread.ancestors, 'thread')
        descendants = reject_hidden_statuses(thread.descendants, 'thread')
        preload_all_status_data(ancestors + descendants)

        render json: {
          ancestors: ancestors.map { |status| serialized_status(status) },
          descendants: descendants.map { |status| serialized_status(status) }
        }
      end

      # POST /api/v1/statuses
      def create
        return render_authentication_required unless current_user
        # 返信先が見つからない・見られないなら、投稿も予約もしない(MastodonのStatusesController#set_threadと同じ)
        return render_error(StatusCreationService::REPLY_NOT_FOUND, :not_found) unless reply_target_visible?

        # Mastodon 4.5公式の引用パラメータ(予約投稿でも同じ)。既存のQuotePost機構にマッピングする
        if params[:quoted_status_id].present?
          @quoted_status = ActivityPubObject.find_by(id: params[:quoted_status_id])
          return render_not_found('Status') unless @quoted_status&.visible_to?(current_user)
          return render_validation_failed('You are not allowed to quote this post') unless QuotePolicy.new(@quoted_status).allows?(current_user)
        end

        # 予約投稿の処理
        return create_scheduled_status if params[:scheduled_at].present?

        @status = StatusCreationService.new(current_user, status_creation_options, quoted_status: @quoted_status).call
        render json: serialized_status(@status), status: :created
      rescue ActiveRecord::RecordInvalid => e
        render_validation_error(e.record)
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
        render_interaction_accounts(@status.reblogs, 'shares')
      end

      # GET /api/v1/statuses/:id/favourited_by
      def favourited_by
        render_interaction_accounts(@status.favourites, 'likes')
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
        quotes = @status.quotes_of_this.includes(:actor, :object).limit(limit_param(DEFAULT_ACCOUNTS_LIMIT))

        # 引用したアクターを返す
        accounts = quotes.map(&:actor).uniq
        render json: accounts.map { |account| serialized_account(account) }
      end

      # GET /api/v1/statuses/:id/quotes (Mastodon 4.5公式: この投稿を引用した投稿一覧)
      # 引用の新しい順に並べ、引用のIDでページングして Link を付ける(件数は既定40・上限80)。承認待ちの引用と、
      # ブロック・ミュートしている相手やこちらをブロックしている相手の引用は出さない
      # (Mastodonの Api::V1::Statuses::QuotesController と同じ)
      def quotes
        limit = [limit_param(DEFAULT_ACCOUNTS_LIMIT), DEFAULT_LIMIT * LIMIT_FACTOR].min
        quote_posts = @status.quotes_of_this.where.not(actor_id: hidden_interaction_actor_ids)
                             .includes(:actor, object: [:actor, :media_attachments, :tags, :poll, { mentions: :actor }])
        # 次のページの位置は、承認待ちを除く前の並びで決める(Mastodonと同じ)
        page = paginate_by_id(quote_posts, limit)
        quoting_statuses = page.reject(&:awaiting_approval?).filter_map(&:object)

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

        # 投稿の属する会話をミュートし、その会話の投稿についての通知を止める
        # (Mastodonの Api::V1::Statuses::MutesController と同じ)
        current_user.mute_conversation!(@status)
        render json: serialized_status(@status)
      end

      # POST /api/v1/statuses/:id/unmute
      def unmute
        return render_authentication_required unless current_user

        current_user.unmute_conversation!(@status)
        render json: serialized_status(@status)
      end

      # PUT /api/v1/statuses/:id
      def update
        return render_authentication_required unless current_user
        return render_not_authorized unless @status.actor == current_user

        edit_params = build_edit_params
        resolve_unknown_mentions(edit_params[:content]) if edit_params.key?(:content)

        if @status.perform_edit!(edit_params)
          # 編集の後の投稿を返す(Mastodonと同じ)。先に読み込んだタグ・メンション・投票は古いので、読み直す
          render json: serialized_status(@status.reload)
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
          text: StatusSourceText.new(@status).text,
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
        json = serialized_status(@status).merge(text: StatusSourceText.new(@status).text)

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

      # 編集した本文に書かれた、まだ知らない他サーバのアカウントを、保存の前に取りに行く
      # (MastodonのProcessMentionsServiceと同じ)。保存のトランザクションの中では相手のサーバへ問い合わせない
      def resolve_unknown_mentions(content)
        @status.resolved_mention_actors = MentionAccountResolver.new(current_user).resolve(content)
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

      # 投稿をブースト・お気に入りしたアカウントを、ブースト・お気に入りの新しい順に、そのIDでページングして返す
      # (Mastodonの RebloggedByAccountsController・FavouritedByAccountsController と同じ)。
      # ブロック・ミュートしている相手と、こちらをブロックしている相手は出さない
      def render_interaction_accounts(interactions, collection_type)
        hidden_ids = current_user ? hidden_interaction_actor_ids : []
        # 他サーバへ問い合わせるかどうかは、相手を除く前の記録の有無で決める
        ask_remote = !@status.local? && pagination_cursor.values.none? && !interactions.exists?

        rows = paginate_by_id(interactions.where.not(actor_id: hidden_ids).includes(:actor), limit_param(DEFAULT_ACCOUNTS_LIMIT))
        @pagination_ids = rows.map(&:id)
        accounts = rows.map(&:actor)
        accounts = fetch_remote_interaction_actors(@status, collection_type).reject { |actor| hidden_ids.include?(actor.id) } if ask_remote

        render json: accounts.map { |account| serialized_account(account) }
      end

      def hidden_interaction_actor_ids
        current_user.blocks.pluck(:target_actor_id) + current_user.active_mutes.pluck(:target_actor_id) +
          current_user.blocked_by.pluck(:actor_id)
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
        actor_uris.take(limit_param(DEFAULT_ACCOUNTS_LIMIT)).filter_map do |uri|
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
