# frozen_string_literal: true

# 位置(offset)で送る一覧のページ分け。コレクションの一覧で使う(Mastodonの Api::V1::CollectionsController・
# InCollectionsController と同じく、Link の next・prev を offset で表す)
module OffsetPagination
  extend ActiveSupport::Concern

  OFFSET_DEFAULT_LIMIT = 40
  # 1回で返す数の上限。Mastodonのコレクションの一覧の上限(100)の2倍
  OFFSET_MAX_LIMIT = 200

  private

  # relation のうち、このページの分を返し、次(続きがあるとき)・前(先頭でないとき)のページの Link を付ける
  def paginate_by_offset(relation)
    records = relation.offset(page_offset).limit(page_limit).to_a
    links = []
    links << %(<#{offset_page_url(page_offset + page_limit)}>; rel="next") if page_offset + records.size < relation.count
    links << %(<#{offset_page_url([page_offset - page_limit, 0].max)}>; rel="prev") if page_offset.positive?
    response.headers['Link'] = links.join(', ') if links.any?
    records
  end

  def page_offset
    params[:offset].to_i.clamp(0, nil)
  end

  def page_limit
    params[:limit].blank? ? OFFSET_DEFAULT_LIMIT : params[:limit].to_i.clamp(1, OFFSET_MAX_LIMIT)
  end

  def offset_page_url(offset)
    "#{request.base_url}#{request.path}?#{{ limit: page_limit, offset: offset }.to_query}"
  end
end
