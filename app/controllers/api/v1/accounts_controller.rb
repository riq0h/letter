# frozen_string_literal: true

module Api
  module V1
    class AccountsController < Api::BaseController
      include TimelineItemSerializer
      include ApiPagination
      include FeaturedTagSerializer
      include AccountRelationshipActions
      include RelationshipSerializer
      include ListSerializer
      include FileUploadHandler

      # 複数のアカウントを一度に取るときの上限。Mastodonの DEFAULT_ACCOUNTS_LIMIT(40)の2倍
      MAX_ACCOUNTS_PER_REQUEST = DEFAULT_ACCOUNTS_LIMIT * 2

      # 必要なスコープはMastodonの Api::V1::Accounts 以下の各コントローラと同じ
      before_action -> { authorize_if_got_token! :read, :'read:accounts' }, only: %i[index show lookup followers following]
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

      # GET /api/v1/accounts?id[]=…
      # 複数のアカウントをまとめて返す(Mastodon 4.3の Api::V1::AccountsController#index と同じ)。重なったidは1つに
      # まとめ、多すぎれば422。見つからないidと凍結したアカウントは結果に入れない。id[] の中の配列やハッシュは
      # 読まない(Mastodonの params.permit(id: []) と同じ)
      def index
        account_ids = Array(params[:id]).grep(String).map(&:to_i).uniq
        too_many = account_ids.size > MAX_ACCOUNTS_PER_REQUEST
        return render_error("一度に取れるアカウントは#{MAX_ACCOUNTS_PER_REQUEST}件までです") if too_many

        accounts = Actor.where(id: account_ids, suspended: [false, nil]).to_a
        preload_account_data(accounts)
        render json: accounts.map { |account| serialized_account(account) }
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
        update_account_attributes { serialized_account(current_user, is_self: true) }
      end

      # GET /api/v1/accounts/:id/statuses
      # 絞り込み(pinned・tagged・only_media・exclude_replies・exclude_reblogs)はMastodonのAccountStatusesFilterと同じ
      def statuses
        service_params = params.permit(:pinned, :tagged, :exclude_replies, :exclude_reblogs, :exclude_direct, :only_media,
                                       :max_id, :since_id, :min_id)

        query = filtered_account_statuses(service_params)
        if truthy?(service_params[:pinned])
          # 固定投稿のみを取得(ほかの絞り込みも当てる)
          pinned_statuses = query.pinned_only(**pagination_cursor).limit(limit_param)
          statuses = pinned_statuses.map(&:object)
        else
          # 通常の投稿を取得
          statuses = query.with_includes.page(limit_param, **pagination_cursor)

          # リブログをマージ(ブースト・メディア・タグのどれかで絞るときは混ぜない)
          if account_reblogs_may_occur?(service_params)
            reblogs = query.visible_reblogs(@account.reblogs)
                           .joins(:object)
                           .where(objects: { visibility: %w[public unlisted] })
                           .includes(object: ActivityPubObject::STATUS_INCLUDES,
                                     actor: { avatar_attachment: :blob, header_attachment: :blob })
            # 他人のプロフィールでは、ブロック・ミュート中の相手の投稿のブーストを出さない(Mastodonと同じ)
            reblogs = UserTimelineQuery.new(current_user).exclude_hidden_reblogs(reblogs) if current_user && current_user != @account
            reblogs = IdPagination.reblog_page(reblogs, limit_param, **pagination_cursor)
            statuses = MergedTimeline.merge(statuses, reblogs, limit_param, oldest_first: params[:min_id].present?).to_a
          end
        end

        # ページの境は、hideのフィルタに一致した投稿を外す前の並びで決める
        @paginated_items = statuses.to_a
        statuses = reject_hidden_statuses(@paginated_items, 'account')

        # preload用にActivityPubObjectのみ抽出（Reblogの場合はobjectを取得）
        preload_all_status_data(statuses.map { |s| s.is_a?(Reblog) ? s.object : s })
        # ブーストを包むアカウントも先読みする(ページに本人の投稿が無いと、投稿の先読みに含まれない)
        preload_account_data(statuses.filter_map { |s| s.actor if s.is_a?(Reblog) }.uniq(&:id))

        render json: statuses.map { |status| serialize_timeline_item(status) }
      end

      # GET /api/v1/accounts/:id/followers
      def followers
        if @account.local?
          followers = paginated_followers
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
          render json: following.map { |followed| serialized_account(followed) }
        else
          # 外部アカウントの場合は空配列を返す（クライアントが外部サーバから直接取得するため）
          render json: []
        end
      end

      # POST /api/v1/accounts/:id/follow
      def follow
        return render_authentication_required unless current_user
        return render_follow_error if cannot_follow_self?
        return render_error('This action is not allowed', :forbidden) if follow_not_allowed?

        existing_follow = find_existing_follow
        return render_existing_follow_response(existing_follow) if existing_follow

        create_new_follow
      end

      # POST /api/v1/accounts/:id/unfollow
      def unfollow
        return render_authentication_required unless current_user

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
        # duration は秒数。0や省略は無期限(Mastodonの MuteService と同じ)
        duration = params[:duration].to_s.to_i
        mute = current_user.mutes.find_or_initialize_by(target_actor: @account)
        mute.notifications = notifications
        mute.expires_at = duration.positive? ? duration.seconds.from_now : nil
        mute.save!
        # 期限が来たら消す(Mastodonの DeleteMuteWorker と同じ)
        DeleteExpiredMutesJob.set(wait_until: mute.expires_at + 1.second).perform_later if mute.expires_at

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

        accounts = AccountSearchService.new(current_user).call(
          params[:q],
          limit: AccountSearchService.clamp_limit(params[:limit]),
          offset: params[:offset],
          resolve: truthy_param?(:resolve),
          following: truthy_param?(:following)
        )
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

        account_ids = Array(params[:id]).grep(String).map(&:to_i)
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

      # フォロー中・申請中の相手には、送られてきた設定だけを反映する(Mastodonの change_follow_options! と同じ)
      def render_existing_follow_response(existing_follow)
        log_existing_follow_status(existing_follow)
        return render_validation_error(existing_follow) unless existing_follow.update(follow_options)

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

      # 他サーバのアカウントの投稿数・フォロー数・フォロワー数は、古くなっていればジョブで読み直す
      # (この応答は今の記録のまま返し、相手のサーバを待たない)。
      # 未ログインでは積まない(誰でも外部への取得を起こせないように)
      def refresh_remote_counts_later(account)
        RemoteActorCountsFetcher.new.sync_later_if_stale(account) if current_user
      end

      # acct(username か username@domain)か、このサーバのアカウントのURL(id の /users/username か、url の /@username)から探す。
      # Mastodon(ResolveAccountService)と同じく、先頭の @ は付いていてもよく、ユーザ名・ドメインの大文字小文字は
      # 区別しない。このサーバのドメインが付いたacctは、このサーバのアカウント。
      # ハンドルを失ったアカウントは「<id>@handle.invalid」で引ける
      def lookup_account(acct, resolve: true)
        return lookup_local_account_url(acct) if acct.match?(/\Ahttps?:\/\//i)

        username, domain = acct.delete_prefix('@').split('@', 2)
        actor = Actor.find_acct(username, domain)
        return actor if actor || !resolve || domain.blank? || domain.casecmp?(Rails.application.config.activitypub.domain)

        # 知らない他サーバのアカウントは、WebFingerで探す
        resolve_remote_account("#{username}@#{domain}")
      end

      # 解釈できないURLは、見つからないものとして扱う
      def lookup_local_account_url(url)
        uri = URI.parse(url)
        return nil unless uri.host&.casecmp?(Rails.application.config.activitypub.domain)

        username = uri.path[/\A\/(?:users\/|@)([^\/]+)\z/, 1]
        Actor.find_by(username: username, local: true) if username
      rescue URI::InvalidURIError
        nil
      end

      def resolve_remote_account(query)
        resolver = Search::RemoteResolverService.new
        resolver.resolve_remote_account(query)
      end

      def set_account_for_featured_tags
        @account = Actor.find(params[:id])
      end

      # フォローした新しい順に並べ、フォローのIDでページングする(Mastodonの FollowerAccountsController・
      # FollowingAccountsController と同じ)
      def paginated_followers
        paginate_by_id(@account.reverse_follows.where(accepted: true).includes(:actor),
                       limit_param(DEFAULT_ACCOUNTS_LIMIT)).map(&:actor)
      end

      def paginated_following
        paginate_by_id(@account.follows.where(accepted: true).includes(:target_actor),
                       limit_param(DEFAULT_ACCOUNTS_LIMIT)).map(&:target_actor)
      end

      # 投稿一覧の絞り込み。固定投稿の一覧にも同じものを当てる
      def filtered_account_statuses(service_params)
        query = AccountStatusesQuery.new(@account, current_user)
        query = query.tagged(service_params[:tagged]) if service_params[:tagged].present?
        query = query.only_media if truthy?(service_params[:only_media])
        query = query.exclude_replies if truthy?(service_params[:exclude_replies])
        query = query.exclude_direct if truthy?(service_params[:exclude_direct])
        query
      end

      # MastodonのAccountStatusesFilter#reblogs_may_occur?と同じ
      def account_reblogs_may_occur?(service_params)
        !truthy?(service_params[:exclude_reblogs]) && !truthy?(service_params[:only_media]) && service_params[:tagged].blank?
      end

      # "true"・"1"などを真、"false"・"0"などを偽と読む(Mastodonのtruthy_param?と同じ)
      def truthy?(value)
        ActiveModel::Type::Boolean.new.cast(value) == true
      end
    end
  end
end
