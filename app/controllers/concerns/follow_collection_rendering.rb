# frozen_string_literal: true

# このサーバのアカウントの、フォロワー・フォロー中のコレクション。だれをフォローしているかは公開せず、
# 件数だけを返す。中身を出さないときは orderedItems も first も付けない(Mastodonが一覧を隠すときと同じ)
module FollowCollectionRendering
  extend ActiveSupport::Concern

  included do
    include ErrorResponseHelper

    skip_before_action :verify_authenticity_token
  end

  private

  def render_follow_collection(name)
    actor = Actor.find_by(username: params[:username], local: true)
    return render_not_found('Actor') unless actor

    collection = {
      '@context' => Rails.application.config.activitypub.context_url,
      'id' => "#{activitypub_base_url}/users/#{actor.username}/#{name}",
      'type' => 'OrderedCollection',
      'totalItems' => actor.public_send(:"#{name}_count")
    }

    render json: collection, content_type: 'application/activity+json; charset=utf-8'
  end
end
