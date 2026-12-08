# frozen_string_literal: true

module Api
  module V2
    class SearchController < Api::BaseController
      include StatusSerializationHelper
      include TagSerializer
      include CollectionSerializer

      before_action -> { doorkeeper_authorize! :read, :'read:search' }
      before_action :require_user!

      # GET /api/v2/search
      def index
        @results = perform_search
        render_search_results
      end

      private

      # 失敗したときは空の結果を返す(失敗はSearchInteractorがログに残している)
      def perform_search
        result = SearchInteractor.search(params, current_user)
        return result.results if result.success?

        { accounts: [], statuses: [], hashtags: [], collections: [] }
      end

      # 投稿とアカウントは、タイムラインと同じ形で返す(MastodonのREST::SearchSerializerと同じく、
      # 投稿はREST::StatusSerializer、アカウントはREST::AccountSerializerと同じ項目)。collections は、
      # 無いときも空の配列で返す(Mastodonと同じ)
      def render_search_results
        statuses = @results[:statuses].to_a
        accounts = @results[:accounts].to_a
        hashtags = @results[:hashtags].to_a
        collections = @results[:collections].to_a
        preload_all_status_data(statuses)
        preload_account_data(accounts)
        preload_hashtag_histories(hashtags)

        render json: {
          accounts: accounts.map { |account| serialized_account(account) },
          statuses: statuses.map { |status| serialized_status(status) },
          hashtags: hashtags.map { |hashtag| serialized_tag(hashtag) },
          collections: collections.map { |collection| serialized_collection(collection) }
        }
      end
    end
  end
end
