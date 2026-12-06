# frozen_string_literal: true

module Api
  module V1
    class ListsController < Api::BaseController
      include AccountSerializer
      include ListSerializer

      # メンバーの一覧の件数。既定はMastodonと同じ40件、上限はMastodonの80件の2倍
      DEFAULT_ACCOUNTS_LIMIT = 40
      MAX_ACCOUNTS_LIMIT = 160
      NOT_FOLLOWED_ERROR = 'Validation failed: Account must be followed before adding it to a list'

      before_action -> { doorkeeper_authorize! :read, :'read:lists' }, only: %i[index show accounts]
      before_action -> { doorkeeper_authorize! :write, :'write:lists' }, except: %i[index show accounts]
      before_action :require_user!
      before_action :set_list, only: %i[show update destroy accounts add_accounts remove_accounts]

      # GET /api/v1/lists
      def index
        lists = current_user.lists.recent
        render json: lists.map { |list| serialized_list(list) }
      end

      # GET /api/v1/lists/:id
      def show
        render json: serialized_list(@list)
      end

      # POST /api/v1/lists
      def create
        list = current_user.lists.build(list_params)

        if list.save
          render json: serialized_list(list)
        else
          render_validation_error(list)
        end
      end

      # PUT /api/v1/lists/:id
      def update
        if @list.update(list_params)
          render json: serialized_list(@list)
        else
          render_validation_error(@list)
        end
      end

      # DELETE /api/v1/lists/:id
      def destroy
        @list.destroy
        render json: {}
      end

      # GET /api/v1/lists/:id/accounts
      # アカウントのIDの新しい順に並べ、max_id・since_id でページングして Link を付ける。limit=0 なら全員を返す
      # (Mastodonの Api::V1::Lists::AccountsController と同じ)
      def accounts
        members = @list.members.order(id: :desc)
        return render json: members.map { |account| serialized_account(account) } if params[:limit].to_s == '0'

        limit = list_accounts_limit
        members = members.where(actors: { id: ...params[:max_id].to_i }) if params[:max_id].present?
        members = members.where(actors: { id: (params[:since_id].to_i + 1).. }) if params[:since_id].present?
        accounts = members.limit(limit).to_a

        set_list_accounts_link(accounts, limit)
        render json: accounts.map { |account| serialized_account(account) }
      end

      # POST /api/v1/lists/:id/accounts
      # 足せるのは、フォローしている(フォローを申し込んでいる)アカウントと自分だけ。知らないIDがあれば404、
      # フォローしていないアカウントがあれば422で、どちらも何も足さない(Mastodonと同じ)
      def add_accounts
        account_ids = Array(params[:account_ids]).first(100)

        return render_validation_failed('No account IDs provided') if account_ids.blank?

        accounts = Actor.where(id: account_ids).to_a
        return render_not_found('Account') if accounts.size < account_ids.map(&:to_s).uniq.size
        return render_validation_failed(NOT_FOLLOWED_ERROR) unless listable?(accounts)

        ActiveRecord::Base.transaction do
          accounts.each { |account| @list.add_member!(account) }
        end

        render json: {}
      end

      # DELETE /api/v1/lists/:id/accounts
      def remove_accounts
        account_ids = Array(params[:account_ids]).first(100)

        return render_validation_failed('No account IDs provided') if account_ids.blank?

        accounts = Actor.where(id: account_ids)

        accounts.each do |account|
          @list.remove_member!(account)
        end

        render json: {}
      end

      private

      def set_list
        @list = current_user.lists.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render_not_found('List')
      end

      def list_params
        params.permit(:title, :replies_policy, :exclusive)
      end

      def list_accounts_limit
        return DEFAULT_ACCOUNTS_LIMIT if params[:limit].blank?

        params[:limit].to_i.abs.clamp(1, MAX_ACCOUNTS_LIMIT)
      end

      # リストに入れられるのは、フォローしている(承認待ちを含む)アカウントと自分(Mastodonの ListAccount と同じ)
      def listable?(accounts)
        followed_ids = current_user.follows.where(target_actor_id: accounts.map(&:id)).pluck(:target_actor_id).to_set
        accounts.all? { |account| account == current_user || followed_ids.include?(account.id) }
      end

      # 次のページ(max_id)と新しい側(since_id)のLink。次は件数ちょうどまで読めたときだけ付ける
      def set_list_accounts_link(accounts, limit)
        return if accounts.empty?

        links = []
        links << %(<#{list_accounts_page_url(max_id: accounts.last.id, limit: limit)}>; rel="next") if accounts.size == limit
        links << %(<#{list_accounts_page_url(since_id: accounts.first.id, limit: limit)}>; rel="prev")
        response.headers['Link'] = links.join(', ')
      end

      def list_accounts_page_url(cursor)
        "#{request.base_url}#{request.path}?#{cursor.to_query}"
      end
    end
  end
end
