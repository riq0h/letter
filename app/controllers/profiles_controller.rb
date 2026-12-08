# frozen_string_literal: true

class ProfilesController < ApplicationController
  include StatusSerializer
  include PaginationHelper
  include TimelineBuilder
  include ActivityPubRequestHandling

  PAGE_SIZE = 30

  # プロフィールのページは同じURLでHTMLとActivityPubのJSONを出し分けるので、Vary: Accept を付ける
  before_action -> { response.headers['Vary'] = 'Accept' }, only: :show
  before_action :find_actor

  def show
    return render_activitypub_profile if strict_activitypub_request?

    @current_tab = params[:tab] || 'posts'
    @posts = load_posts_for_tab(@current_tab)
    setup_pagination

    render partial: 'more_posts' if params[:max_id].present?

    # フォロー・フォロワー数
    @followers_count = @actor.followers_count
    @following_count = @actor.following_count
    @posts_count = @actor.posts_count
  end

  private

  def render_activitypub_profile
    render json: @actor.to_activitypub(request),
           content_type: 'application/activity+json; charset=utf-8'
  end

  def load_posts_for_tab(tab)
    case tab
    when 'media'
      load_user_media_posts
    else
      load_user_posts
    end
  end

  def find_actor
    username = params[:username]
    @actor = Actor.find_by(username: username, local: true)

    return render_page_not_found unless @actor

    # 凍結されたアカウントのプロフィールは出さない(Mastodonの AccountOwnedConcern#check_account_suspension と同じ403)
    return unless @actor.suspended?

    render 'errors/not_found', status: :forbidden, formats: [:html]
  end

  def load_user_posts
    # ページネーション・件数制限はSQL側で行う
    # （全投稿をロードしてRubyでソートすると投稿数に比例して遅くなる）
    reference_time = params[:max_id].present? ? extract_reference_time_from_max_id : nil

    posts = load_user_post_objects
    reblogs = load_user_reblog_objects
    if reference_time
      posts = posts.where(published_at: ...reference_time)
      reblogs = reblogs.where(created_at: ...reference_time)
    end

    # 固定した投稿を先頭に出すのは最初のページだけ。続きのページでは読まない
    pinned_posts = reference_time ? [] : load_pinned_posts
    timeline_items = build_user_timeline_items(posts.limit(PAGE_SIZE), reblogs.limit(PAGE_SIZE), pinned_posts)
    apply_user_timeline_sorting_and_pagination(timeline_items)
  end

  def load_user_post_objects
    ActivityPubObject
      .joins(:actor)
      .where(actor: @actor)
      .where(visibility: %w[public unlisted])
      .where(object_type: 'Note')
      .where(local: true)
      .preload(ActivityPubObject::WEB_CARD_INCLUDES)
      .order(published_at: :desc, id: :desc)
  end

  def load_user_reblog_objects
    Reblog.joins(:actor, :object)
          .where(actor: @actor)
          .distributable
          .where(objects: { visibility: %w[public unlisted] })
          .preload(:actor, object: ActivityPubObject::WEB_CARD_INCLUDES)
          .order(created_at: :desc, id: :desc)
  end

  def build_user_timeline_items(posts, reblogs, pinned_posts)
    # Pinned postsを先に追加（最上部に表示）
    timeline_items = pinned_posts.map do |pinned_status|
      build_pinned_timeline_item(pinned_status.object)
    end

    posts.each do |post|
      # Pinned postsも元の時系列位置に表示するため、重複除外は行わない
      timeline_items << build_post_timeline_item(post)
    end

    reblogs.each do |reblog|
      timeline_items << build_reblog_timeline_item(reblog)
    end

    timeline_items
  end

  # 公開ページなので、ほかの投稿と同じく公開・未収載のものだけを出す
  def load_pinned_posts
    @actor.pinned_statuses
          .joins(:object)
          .where(objects: { visibility: %w[public unlisted] })
          .preload(object: ActivityPubObject::WEB_CARD_INCLUDES)
          .ordered
  end

  def apply_user_timeline_sorting_and_pagination(timeline_items)
    # Pinned statusとその他を分離
    pinned_items = timeline_items.select { |item| item[:type] == :pinned_post }
    other_items = timeline_items.reject { |item| item[:type] == :pinned_post }

    # その他の投稿のみを時刻順でソート
    other_items.sort_by! { |item| -item[:published_at].to_i }

    # Pinned statusを最上部に、その後にその他の投稿を配置
    sorted_items = pinned_items + other_items

    # ページネーション処理
    sorted_items = apply_timeline_pagination_filters(sorted_items)
    sorted_items.take(30)
  end

  def load_user_media_posts
    query = ActivityPubObject
            .joins(:actor)
            .with_current_media
            .where(actor: @actor)
            .where(visibility: %w[public unlisted])
            .where(object_type: 'Note')
            .where(local: true)
            .preload(ActivityPubObject::WEB_CARD_INCLUDES)
            .order(published_at: :desc)
            .distinct

    posts = apply_pagination_filters(query).limit(30)

    # タイムライン形式に変換
    posts.map { |post| build_post_timeline_item(post) }
  end

  def apply_timeline_pagination_filters(timeline_items)
    return timeline_items if params[:max_id].blank?

    reference_time = extract_reference_time_from_max_id
    return timeline_items unless reference_time

    filter_timeline_items_by_time(timeline_items, reference_time)
  end

  def find_post_by_id(id)
    numeric_id = id.to_s.start_with?('post_') ? id.sub('post_', '') : id
    ActivityPubObject.find_by(id: numeric_id)
  end

  def check_older_posts_available
    return false unless @posts.any?

    # タイムライン形式の場合（mediaタブも含む）
    last_item_time = @posts.last[:published_at]

    if @current_tab == 'media'
      base_query = base_media_query
      base_query.exists?(['published_at < ?', last_item_time])
    else
      # より古い投稿またはリポストがあるかチェック
      older_posts_exist = base_posts_query.exists?(['published_at < ?', last_item_time])
      older_reblogs_exist = Reblog.joins(:actor, :object)
                                  .where(actor: @actor)
                                  .distributable
                                  .where(objects: { visibility: %w[public unlisted] })
                                  .exists?(['reblogs.created_at < ?', last_item_time])

      older_posts_exist || older_reblogs_exist
    end
  end

  def base_posts_query
    ActivityPubObject
      .joins(:actor)
      .where(actor: @actor)
      .where(visibility: %w[public unlisted])
      .where(object_type: 'Note')
      .where(local: true)
  end

  def base_media_query
    ActivityPubObject
      .joins(:actor)
      .with_current_media
      .where(actor: @actor)
      .where(visibility: %w[public unlisted])
      .where(object_type: 'Note')
      .where(local: true)
      .distinct
  end
end
