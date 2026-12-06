# frozen_string_literal: true

module Api
  module V1
    class AccountsController < Api::BaseController # rubocop:disable Metrics/ClassLength
      include StatusSerializationHelper
      include ApiPagination
      include FeaturedTagSerializer
      include AccountRelationshipActions
      include RelationshipSerializer
      include ListSerializer
      include FileUploadHandler

      # 必要なスコープはMastodonの Api::V1::Accounts 以下の各コントローラと同じ
      before_action -> { authorize_if_got_token! :read, :'read:accounts' }, only: %i[show lookup followers following]
      before_action -> { authorize_if_got_token! :read, :'read:statuses' }, only: [:statuses]
      before_action -> { doorkeeper_authorize! :profile, :read, :'read:accounts' }, only: [:verify_credentials]
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: %i[update_credentials note]
      before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, only: [:search]
      before_action -> { doorkeeper_authorize! :read, :'read:follows' }, only: [:relationships]
      before_action -> { doorkeeper_authorize! :read, :'read:lists' }, only: [:lists]
      before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, only: %i[follow unfollow]
      before_action -> { doorkeeper_authorize! :follow, :write, :'write:blocks' }, only: %i[block unblock]
      before_action -> { doorkeeper_authorize! :follow, :write, :'write:mutes' }, only: %i[mute unmute]
      after_action :insert_pagination_headers, only: %i[statuses followers following]
      before_action :set_account, only: %i[show statuses followers following follow unfollow block unblock mute unmute note lists]
      before_action :set_account_for_featured_tags, only: [:featured_tags]

      # GET /api/v1/accounts/verify_credentials
      def verify_credentials
        return render_authentication_required unless current_user

        render json: serialized_account(current_user, is_self: true)
      end

      # GET /api/v1/accounts/:id
      def show
        refresh_remote_counts_later(@account)
        render json: serialized_account(@account)
      end

      # PATCH /api/v1/accounts/update_credentials
      def update_credentials
        return render_authentication_required unless current_user

        process_file_uploads
        update_account_attributes
      end

      # GET /api/v1/accounts/:id/statuses
      # 絞り込み(pinned・tagged・only_media・exclude_replies・exclude_reblogs)はMastodonのAccountStatusesFilterと同じ
      def statuses
        service_params = params.permit(:pinned, :tagged, :exclude_replies, :exclude_reblogs, :exclude_direct, :only_media,
                                       :max_id, :since_id, :min_id)

        query = filtered_account_statuses(service_params)
        if truthy?(service_params[:pinned])
          # 固定投稿のみを取得(ほかの絞り込みも当てる)
          pinned_statuses = query.pinned_only.limit(limit_param)
          statuses = pinned_statuses.map(&:object)
        else
          # 通常の投稿を取得
          statuses = query.with_includes.ordered.limit(limit_param).call

          # リブログをマージ(ブースト・メディア・タグのどれかで絞るときは混ぜない)
          if account_reblogs_may_occur?(service_params)
            reblogs = @account.reblogs
                              .joins(:object)
                              .where(objects: { visibility: %w[public unlisted] })
                              .includes(object: [:actor, :media_attachments, :tags, :poll, { mentions: :actor }],
                                        actor: { avatar_attachment: :blob, header_attachment: :blob })
                              .order(created_at: :desc)
            # 他人のプロフィールでは、ブロック・ミュート中の相手の投稿のブーストを出さない(Mastodonと同じ)
            reblogs = UserTimelineQuery.new(current_user).exclude_hidden_reblogs(reblogs) if current_user && current_user != @account
            reblogs = apply_reblog_pagination_filters(reblogs, service_params).limit(limit_param)
            statuses = MergedTimeline.merge(statuses, reblogs, limit_param).to_a
          end
        end

        # preload用にActivityPubObjectのみ抽出（Reblogの場合はobjectを取得）
        preload_all_status_data(statuses.map { |s| s.is_a?(Reblog) ? s.object : s })
        # ブーストを包むアカウントも先読みする(ページに本人の投稿が無いと、投稿の先読みに含まれない)
        preload_account_data(statuses.filter_map { |s| s.actor if s.is_a?(Reblog) }.uniq(&:id))

        @paginated_items = statuses
        render json: statuses.map { |status|
          if status.is_a?(Reblog)
            reblogged = serialized_status(status.object)
            reblogged.merge(
              id: status.timeline_id,
              created_at: status.created_at.iso8601,
              account: serialized_account(status.actor),
              reblog: reblogged,
              content: '',
              visibility: status.object.visibility
            )
          else
            serialized_status(status)
          end
        }
      end

      # GET /api/v1/accounts/:id/followers
      def followers
        if @account.local?
          followers = paginated_followers
          @paginated_items = followers
          render json: followers.map { |follower| serialized_account(follower) }
        else
          # 外部アカウントの場合は空配列を返す（クライアントが外部サーバから直接取得するため）
          render json: []
        end
      end

      # GET /api/v1/accounts/:id/following
      def following
        if @account.local?
          following = paginated_following
          @paginated_items = following
          render json: following.map { |followed| serialized_account(followed) }
        else
          # 外部アカウントの場合は空配列を返す（クライアントが外部サーバから直接取得するため）
          render json: []
        end
      end

      # POST /api/v1/accounts/:id/follow
      def follow
        return render_follow_error if cannot_follow_self?

        existing_follow = find_existing_follow
        return render_existing_follow_response(existing_follow) if existing_follow

        create_new_follow
      end

      # POST /api/v1/accounts/:id/unfollow
      def unfollow
        follow = current_user.follows.find_by(target_actor: @account)
        follow&.unfollow!

        render json: serialized_relationship(@account)
      end

      # POST /api/v1/accounts/:id/block
      def block
        return render_authentication_required unless current_user
        return render_self_action_forbidden('block') if @account == current_user

        process_block_action
        render json: serialized_relationship(@account)
      end

      # POST /api/v1/accounts/:id/unblock
      def unblock
        return render_authentication_required unless current_user

        block = current_user.blocks.find_by(target_actor: @account)
        block&.destroy

        render json: serialized_relationship(@account)
      end

      # POST /api/v1/accounts/:id/mute
      def mute
        return render_authentication_required unless current_user
        return render_self_action_forbidden('mute') if @account == current_user

        # 省略時や空のときは通知もミュートする(Mastodonと同じ)。フォームやクエリの "false"・"0" は偽と読む
        notifications_value = ActiveModel::Type::Boolean.new.cast(params[:notifications])
        notifications = notifications_value.nil? || notifications_value
        mute = current_user.mutes.find_or_initialize_by(target_actor: @account)
        mute.notifications = notifications
        mute.save!

        render json: serialized_relationship(@account)
      end

      # POST /api/v1/accounts/:id/unmute
      def unmute
        return render_authentication_required unless current_user

        mute = current_user.mutes.find_by(target_actor: @account)
        mute&.destroy

        render json: serialized_relationship(@account)
      end

      # GET /api/v1/accounts/search
      def search
        return render_authentication_required unless current_user

        query = params[:q].to_s.strip
        limit = [params.fetch(:limit, 40).to_i, 80].min
        resolve = params[:resolve] == 'true'

        return render json: [] if query.blank?

        accounts = search_accounts(query, limit, resolve: resolve)
        render json: accounts.map { |account| serialized_account(account) }
      end

      # GET /api/v1/accounts/:id/featured_tags
      def featured_tags
        featured_tags = @account.featured_tags.includes(:tag).recent
        render json: featured_tags.map { |featured_tag| serialized_featured_tag(featured_tag) }
      end

      # GET /api/v1/accounts/lookup
      # Mastodonと同じくログインなしでも引ける。ただし未ログインでは他サーバへの問い合わせ(WebFinger)はせず、
      # 既知のアカウントだけを返す(誰でも外部への取得を起こせないように)
      def lookup
        acct = params[:acct].to_s.strip
        return render_missing_parameter('acct') if acct.blank?

        account = lookup_account(acct, resolve: current_user.present?)
        if account
          refresh_remote_counts_later(account)
          render json: serialized_account(account)
        else
          render_not_found
        end
      end

      # GET /api/v1/accounts/relationships
      def relationships
        return render_authentication_required unless current_user

        account_ids = Array(params[:id]).map(&:to_i)
        accounts = Actor.where(id: account_ids)
        preload_relationships(account_ids)

        # すべての要求されたIDに対してrelationshipを返す（存在しないものは空のrelationship）
        relationships = account_ids.map do |id|
          account = accounts.find { |a| a.id == id }
          if account
            serialized_relationship(account)
          else
            # 存在しないアカウントの場合、デフォルトrelationshipを返す
            { id: id.to_s, following: false, followed_by: false, showing_reblogs: true, notifying: false, requested: false, blocking: false,
              blocked_by: false, domain_blocking: false, muting: false, muting_notifications: false, endorsed: false,
              languages: nil, requested_by: false, note: '' }
          end
        end

        render json: relationships
      end

      # GET /api/v1/accounts/:id/lists
      def lists
        return render_authentication_required unless current_user

        lists = current_user.lists
                            .joins(:list_memberships)
                            .where(list_memberships: { actor_id: @account.id })

        render json: lists.map { |list| serialized_list(list) }
      end

      # POST /api/v1/accounts/:id/note
      def note
        return render_authentication_required unless current_user

        comment = params[:comment] || ''

        if comment.blank?
          current_user.account_notes.find_by(target_actor: @account)&.destroy
        else
          note = current_user.account_notes.find_or_initialize_by(target_actor: @account)
          note.comment = comment

          return render_validation_failed_with_details('Failed to save note', note.errors.full_messages) unless note.save
        end

        render json: serialized_relationship(@account)
      end

      private

      def cannot_follow_self?
        @account == current_user
      end

      def render_follow_error
        render_self_action_forbidden('follow')
      end

      def find_existing_follow
        current_user.follows.find_by(target_actor: @account)
      end

      def render_existing_follow_response(existing_follow)
        log_existing_follow_status(existing_follow)
        render json: serialized_relationship(@account)
      end

      def log_existing_follow_status(existing_follow)
        if existing_follow.accepted?
          Rails.logger.info "Already following #{@account.ap_id}"
        else
          Rails.logger.info "Follow request already sent to #{@account.ap_id}"
        end
      end

      def set_account
        @account = Actor.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render_not_found
      end

      def account_params
        params.permit(:display_name, :note, :locked, :bot, :discoverable, :indexable, :avatar, :header,
                      fields_attributes: %i[name value])
      end

      def process_block_action
        ActiveRecord::Base.transaction do
          # ブロックを先に作成して、並行リクエストでフォローが再作成されるのを防ぐ
          current_user.blocks.find_or_create_by(target_actor: @account)

          # 既存のフォロー関係を削除（双方向）
          @account.follows.find_by(target_actor: current_user)&.destroy
          current_user.follows.find_by(target_actor: @account)&.destroy

          # ブロックした相手からの通知も消す(Mastodonと同じ)
          Notification.where(account: current_user, from_account: @account).delete_all
        end
      end

      def search_accounts(query, limit, resolve: false)
        # ローカル検索を実行
        sanitized_query = ActiveRecord::Base.sanitize_sql_like(query)
        local_accounts = Actor.where(
          "username LIKE ? ESCAPE '\\' OR display_name LIKE ? ESCAPE '\\'",
          "%#{sanitized_query}%", "%#{sanitized_query}%"
        ).limit(limit)

        # resolveがtrueで、ローカル結果が少ない場合はWebFinger解決を試行
        if resolve && local_accounts.count < limit && query.include?('@')
          remote_account = resolve_remote_account(query)
          local_accounts = [remote_account] + local_accounts.to_a if remote_account && local_accounts.exclude?(remote_account)
        end

        local_accounts
      end

      # 他サーバのアカウントの投稿数・フォロー数・フォロワー数は、古くなっていればジョブで読み直す
      # (この応答は今の記録のまま返し、相手のサーバを待たない)。
      # 未ログインでは積まない(誰でも外部への取得を起こせないように)
      def refresh_remote_counts_later(account)
        RemoteActorCountsFetcher.new.sync_later_if_stale(account) if current_user
      end

      def lookup_account(acct, resolve: true)
        # URL形式の場合
        if acct.match?(/^https?:\/\//)
          uri = URI.parse(acct)
          return nil unless uri.host == Rails.application.config.activitypub.domain

          # /users/username 形式のパスを解析
          if uri.path =~ /^\/users\/([^\/]+)$/
            username = ::Regexp.last_match(1)
            Actor.find_by(username: username, local: true)
          end
        elsif acct.include?('@')
          username, domain = acct.split('@', 2)
          # 自サーバのドメイン付き(user@このサーバ)はローカルユーザ
          return Actor.find_by(username: username, local: true) if domain.casecmp?(Rails.application.config.activitypub.domain)

          # まずローカルDBから検索
          actor = Actor.find_by(username: username, domain: domain)

          # 見つからない場合はWebFinger解決を試行
          actor ||= resolve_remote_account(acct) if resolve

          actor
        else
          Actor.find_by(username: acct, local: true)
        end
      end

      def resolve_remote_account(query)
        resolver = Search::RemoteResolverService.new
        resolver.resolve_remote_account(query)
      end

      def set_account_for_featured_tags
        @account = Actor.find(params[:id])
      end

      def paginated_followers
        base_query = @account.followers.order(id: :desc)

        if params[:max_id].present?
          # max_idより小さいIDのフォロワーを取得
          base_query = base_query.where(actors: { id: ...(params[:max_id]) })
        end

        if params[:since_id].present?
          # since_idより大きいIDのフォロワーを取得
          base_query = base_query.where('actors.id > ?', params[:since_id])
        end

        base_query.limit(limit_param)
      end

      def paginated_following
        base_query = @account.followed_actors.order(id: :desc)

        if params[:max_id].present?
          # max_idより小さいIDのフォロー中アカウントを取得
          base_query = base_query.where(actors: { id: ...(params[:max_id]) })
        end

        if params[:since_id].present?
          # since_idより大きいIDのフォロー中アカウントを取得
          base_query = base_query.where('actors.id > ?', params[:since_id])
        end

        base_query.limit(limit_param)
      end

      # 投稿一覧の絞り込み。固定投稿の一覧にも同じものを当てる
      def filtered_account_statuses(service_params)
        query = AccountStatusesQuery.new(@account, current_user)
        query = query.tagged(service_params[:tagged]) if service_params[:tagged].present?
        query = query.only_media if truthy?(service_params[:only_media])
        query = query.exclude_replies if truthy?(service_params[:exclude_replies])
        query = query.exclude_direct if truthy?(service_params[:exclude_direct])
        query.paginate(max_id: service_params[:max_id], since_id: service_params[:since_id], min_id: service_params[:min_id])
      end

      # MastodonのAccountStatusesFilter#reblogs_may_occur?と同じ
      def account_reblogs_may_occur?(service_params)
        !truthy?(service_params[:exclude_reblogs]) && !truthy?(service_params[:only_media]) && service_params[:tagged].blank?
      end

      # "true"・"1"などを真、"false"・"0"などを偽と読む(Mastodonのtruthy_param?と同じ)
      def truthy?(value)
        ActiveModel::Type::Boolean.new.cast(value) == true
      end

      def apply_reblog_pagination_filters(query, service_params)
        if service_params[:max_id].present?
          max_time = snowflake_to_time(service_params[:max_id])
          query = query.where(reblogs: { created_at: ...max_time }) if max_time
        end
        if service_params[:since_id].present?
          since_time = snowflake_to_time(service_params[:since_id])
          query = query.where('reblogs.created_at > ?', since_time) if since_time
        end
        if service_params[:min_id].present?
          min_time = snowflake_to_time(service_params[:min_id])
          query = query.where('reblogs.created_at > ?', min_time) if min_time
        end
        query
      end

      def snowflake_to_time(id)
        return nil if id.blank?

        Letter::Snowflake.extract_timestamp(id)
      rescue ArgumentError, RangeError
        nil
      end
    end
  end
end
