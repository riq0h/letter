# frozen_string_literal: true

module ApiPagination
  extend ActiveSupport::Concern

  # 投稿の一覧とアカウントの一覧の既定の件数(Mastodonの DEFAULT_STATUSES_LIMIT・DEFAULT_ACCOUNTS_LIMIT と同じ)
  DEFAULT_LIMIT = 20
  DEFAULT_ACCOUNTS_LIMIT = 40
  LIMIT_FACTOR = 4

  private

  # 一覧を返すアクションは @paginated_items に返した項目を新しい順で入れる。LinkのIDを項目とは別のものに
  # するときは @pagination_ids に、limit_param の既定以外の件数で読んだときは @pagination_limit に入れる
  def insert_pagination_headers
    set_pagination_headers if @paginated_items.present?
  end

  def set_pagination_headers(items = @paginated_items)
    links = pagination_links(items)
    response.headers['Link'] = links if links.present?
    response.headers['X-Total-Count'] = total_count(items).to_s if include_total_count?
  end

  # Mastodonの Api::Pagination と同じ形のLink。next は max_id(最後の項目より古い側)、
  # prev は min_id(最初の項目の直後から)
  def pagination_links(items)
    ids = @pagination_ids || extract_ids(items.to_a)
    return '' if ids.empty?

    links = []
    links << link_next(ids) if next_page_expected?(ids)
    links << link_prev(ids)
    links.join(', ')
  end

  # 続きがありそうなときだけ next を出す(Mastodonの records_continue? と同じ)
  def next_page_expected?(ids)
    ids.size >= (@pagination_limit || limit_param)
  end

  def extract_ids(records)
    records.filter_map do |record|
      case record
      when ActivityPubObject
        record.id
      when Reblog
        # リブログの場合はSnowflake互換のtimeline_idを使用
        record.timeline_id
      when Hash
        # objectキーを持つハッシュのタイムラインアイテムを処理
        if record[:object].is_a?(ActivityPubObject)
          record[:object].id
        elsif record[:object].is_a?(Reblog)
          record[:object].timeline_id
        end
      else
        record.id if record.respond_to?(:id)
      end
    end
  end

  def link_next(ids)
    "<#{api_pagination_url(max_id: ids.last)}>; rel=\"next\""
  end

  def link_prev(ids)
    "<#{api_pagination_url(min_id: ids.first)}>; rel=\"prev\""
  end

  def api_pagination_url(cursor)
    url_params = request.query_parameters.except('max_id', 'since_id', 'min_id').merge(cursor.stringify_keys)
    url_params['limit'] = @pagination_limit || limit_param

    "#{request.base_url}#{request.path}?#{url_params.to_query}"
  end

  # リクエストのページ位置(IdPagination に渡す形)
  def pagination_cursor
    { max_id: params[:max_id].presence, since_id: params[:since_id].presence, min_id: params[:min_id].presence }
  end

  # relationをIDでページングし、新しい順の配列で返す
  def paginate_by_id(relation, limit = limit_param, column: nil)
    IdPagination.page(relation, limit, **pagination_cursor, column: column)
  end

  def apply_collection_pagination(collection, table_name)
    collection = collection.where(id: ...(params[:max_id])) if params[:max_id].present?
    collection = collection.where("#{table_name}.id > ?", params[:since_id]) if params[:since_id].present?
    collection = collection.where("#{table_name}.id > ?", params[:min_id]) if params[:min_id].present?
    collection
  end

  # 件数の指定。上限は既定の LIMIT_FACTOR 倍(Mastodonの limit_param は2倍。それよりゆるくしている)
  def limit_param(default = DEFAULT_LIMIT)
    return default if params[:limit].blank?

    params[:limit].to_i.clamp(1, default * LIMIT_FACTOR)
  end

  def include_total_count?
    # オプション: 一部のエンドポイントで総数ヘッダーを追加
    false
  end

  def total_count(items)
    return items.count if items.respond_to?(:count)

    items.size
  end
end
