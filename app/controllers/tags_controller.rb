# frozen_string_literal: true

class TagsController < ApplicationController
  include TimelineBuilder

  PAGE_SIZE = 30

  def show
    @tag = Tag.find_by(name: normalized_tag_name)

    unless @tag
      render 'errors/not_found', status: :not_found
      return
    end

    @posts = load_tag_timeline
    @page_title = "##{@tag.display_name.presence || @tag.name}"

    return if params[:max_id].blank?

    render partial: 'more_posts'
  end

  private

  def normalized_tag_name
    params[:name].unicode_normalize(:nfkc).strip.downcase
  end

  # 1ページぶんだけをSQLで読む。並びは投稿のIDの新しい順(APIのタグのタイムライン、MastodonのTagFeedと同じ)で、
  # 続きは max_id の投稿より古いIDから読む。IDはタグ付けの索引(tag_id, object_id)の順なので、
  # タグの投稿が多くても、読むのはこのページの行だけになる
  def load_tag_timeline
    ids = tag_post_ids(PAGE_SIZE + 1)
    @more_posts_available = ids.size > PAGE_SIZE
    ids = ids.first(PAGE_SIZE)

    posts = ActivityPubObject.where(id: ids)
                             .includes(:actor, :media_attachments, quote_posts: { quoted_object: %i[actor media_attachments] })
                             .index_by(&:id)
    items = ids.filter_map { |id| posts[id] }.map { |post| build_post_timeline_item(post) }
    @older_max_id = get_post_display_id(items.last) if items.any?
    items
  end

  def tag_post_ids(count)
    object_id = ObjectTag.arel_table[:object_id]
    scope = ObjectTag.joins(:object)
                     .where(tag_id: @tag.id)
                     .where(objects: { visibility: 'public' })
    scope = scope.where(object_id.lt(max_post_id)) if max_post_id
    scope.order(object_id.desc).limit(count).pluck(:object_id)
  end

  # max_id は「post_<投稿のID>」の形(get_post_display_id)
  def max_post_id
    params[:max_id].to_s.delete_prefix('post_').presence
  end
end
