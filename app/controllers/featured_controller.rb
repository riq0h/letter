# frozen_string_literal: true

class FeaturedController < ApplicationController
  include ErrorResponseHelper

  before_action :set_actor

  def show
    # Featured collection（ピン留め投稿）
    pinned_statuses = @actor.pinned_statuses
                            .includes(object: [:actor])
                            .ordered
                            .map(&:object)

    # 公開・未収載の投稿だけを本文ごと載せ、フォロワー限定などはIDだけにする(Mastodonと同じ)。
    # IDを取得しに来ても、閲覧できない相手には投稿のURLが404を返す
    ordered_items = pinned_statuses.map do |status|
      status.publicly_accessible? ? status.to_activitypub.except('@context') : status.ap_id
    end

    # 載せる投稿の@contextは外すので、投稿で使う語もコレクションの側で定義する
    featured_collection = {
      '@context' => ActivityPubObjectSerializer::POST_CONTEXT,
      'id' => "#{activitypub_base_url}/users/#{@actor.username}/collections/featured",
      'type' => 'OrderedCollection',
      'totalItems' => ordered_items.size,
      'orderedItems' => ordered_items
    }

    render json: featured_collection, content_type: 'application/activity+json; charset=utf-8'
  end

  # 注目のハッシュタグ(MastodonのActivityPub::CollectionsControllerの tags と同じく、順序の無いCollectionの
  # Hashtag)。href はこのサーバのハッシュタグのページ
  def tags
    items = @actor.featured_tags.includes(:tag).recent.map do |featured_tag|
      { 'type' => 'Hashtag', 'href' => featured_tag.tag.url, 'name' => "##{featured_tag.tag.displayed_name}" }
    end

    render json: {
      '@context' => Rails.application.config.activitypub.context_url,
      'id' => "#{activitypub_base_url}/users/#{@actor.username}/collections/tags",
      'type' => 'Collection',
      'totalItems' => items.size,
      'items' => items
    }, content_type: 'application/activity+json; charset=utf-8'
  end

  private

  def set_actor
    @actor = Actor.find_by(username: params[:username], local: true)
    render_not_found('Actor') unless @actor
  end
end
