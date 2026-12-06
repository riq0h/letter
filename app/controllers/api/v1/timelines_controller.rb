# frozen_string_literal: true

module Api
  module V1
    class TimelinesController < Api::BaseController
      include TimelineItemSerializer
      include ApiPagination

      PaginationItem = Struct.new(:id)

      # Mastodon 5.0互換: ホームTLのサーバ側フィルタ
      HOME_FILTER_PARAMS = %i[exclude_direct exclude_reblogs exclude_quotes exclude_replies].freeze

      before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: [:home]
      before_action -> { doorkeeper_authorize! :read, :'read:lists' }, only: [:list]
      before_action -> { authorize_if_got_token! :read, :'read:statuses' }, only: %i[public tag]
      after_action :insert_pagination_headers

      # GET /api/v1/timelines/home
      def home
        return render_authentication_required unless current_user

        filters = HOME_FILTER_PARAMS.map { |key| params[key].presence }.join(',')
        cache_key = "timeline:home:#{current_user.id}:#{params[:max_id]}:#{params[:since_id]}:#{params[:min_id]}:" \
                    "#{effective_timeline_limit}:#{filters}"
        cached = Rails.cache.fetch(cache_key, expires_in: 5.seconds) do
          retries = 0
          begin
            build_home_timeline_data
          rescue ActiveRecord::StatementInvalid => e
            raise unless e.message.include?('database is locked') && retries < 2

            retries += 1
            sleep(0.1 * retries)
            retry
          end
        end

        # ページネーションヘッダー用にIDリストから最小オブジェクトを構築
        @paginated_items = cached[:pagination_ids]&.map { |id| PaginationItem.new(id) }
        render json: cached[:json]
      end

      # GET /api/v1/timelines/public
      def public
        timeline_query = TimelineQuery.new(current_user, public_timeline_params)
        statuses = timeline_query.build_public_timeline

        render_filtered_timeline(statuses, 'public')
      end

      # GET /api/v1/timelines/tag/:hashtag
      def tag
        timeline_query = TimelineQuery.new(current_user, tag_timeline_params)
        statuses = timeline_query.build_hashtag_timeline(params[:hashtag])

        render_filtered_timeline(statuses, 'public')
      end

      # GET /api/v1/timelines/list/:id
      def list
        return render_authentication_required unless current_user

        list = current_user.lists.find_by(id: params[:id])
        return render_not_found('List') unless list

        timeline_items = TimelineQuery.new(current_user, timeline_params).build_list_timeline(list)
        @paginated_items = timeline_items
        visible = reject_hidden_statuses(timeline_items, 'home')
        preload_timeline_items(visible)

        render json: visible.map { |item| serialize_timeline_item(item) }
      end

      private

      # タイムラインは、返したものがあれば必ず next を出す(Mastodonの Api::V1::Timelines::BaseController と同じ)。
      # 見せない投稿を除いたり件数を丸めたりするので、返した件数では続きの有無が分からない
      def next_page_expected?(_ids)
        true
      end

      # hideのフィルタに一致した投稿を外して返す。ページの境は外す前の並びで決めるので、
      # 外した投稿があっても、次のページは続きから始まる
      def render_filtered_timeline(statuses, filter_context)
        @paginated_items = statuses.to_a
        visible = reject_hidden_statuses(@paginated_items, filter_context)
        preload_all_status_data(visible)

        render json: visible.map { |status| serialized_status(status) }
      end

      def build_home_timeline_data
        timeline_query = TimelineQuery.new(current_user, timeline_params)
        fetched_items = timeline_query.build_home_timeline
        timeline_items = reject_hidden_statuses(fetched_items, 'home')
        preload_timeline_items(timeline_items)

        {
          json: timeline_items.map { |item| serialize_timeline_item(item) },
          pagination_ids: extract_ids(fetched_items)
        }
      end

      # 投稿とブーストの並びの先読み。ブーストした人のアカウントも先読みする
      def preload_timeline_items(timeline_items)
        preload_all_status_data(timeline_items.filter_map { |item| item.is_a?(Reblog) ? item.object : item })
        preload_account_data(timeline_items.filter_map { |item| item.actor if item.is_a?(Reblog) }.uniq(&:id))
      end

      def timeline_params
        params.permit(:max_id, :since_id, :min_id, :local, *HOME_FILTER_PARAMS).merge(limit: effective_timeline_limit)
      end

      # 絞り込み(local・remote・only_media)はMastodonのApi::V1::Timelines::PublicControllerと同じ
      def public_timeline_params
        max_limit = current_user ? 40 : 20
        limit = params[:limit].present? ? params[:limit].to_i.clamp(1, max_limit) : 20
        # 認証ユーザには下限フロアを適用(匿名アクセスには適用しない=乱用防止)
        limit = [limit, timeline_limit_floor].max if current_user && timeline_limit_floor.positive?
        params.permit(:max_id, :since_id, :min_id, :local, :remote, :only_media).merge(limit: limit)
      end

      # 絞り込み(local・remote・only_media・any・all・none)はMastodonのApi::V1::Timelines::TagControllerと同じ。
      # any・all・noneは配列(any[]=...)でも1つの値(any=...)でも受け取る
      def tag_timeline_params
        params.permit(:max_id, :since_id, :min_id, :local, :remote, :only_media, :any, :all, :none, any: [], all: [], none: [])
              .merge(limit: effective_timeline_limit)
      end

      # クライアントが要求したlimitに設定値の下限を適用した実効limit。
      # Moshidon等はlimit=20固定で送ってくるため、サーバ側で引き上げない限り
      # 1回の読み込み件数を増やせない。匿名アクセスには適用しない。
      def effective_timeline_limit
        @effective_timeline_limit ||= begin
          limit = limit_param
          limit = [limit, timeline_limit_floor].max if current_user && timeline_limit_floor.positive?
          limit
        end
      end

      def timeline_limit_floor
        @timeline_limit_floor ||= InstanceConfig.get('timeline_limit_floor').to_i.clamp(0, 500)
      end
    end
  end
end
