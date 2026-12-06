# frozen_string_literal: true

require 'rails_helper'

# タイムラインの返信の扱い
# - タグのタイムラインは、公開の投稿だけを、返信も含めて並べる。ログインしていてもいなくても同じ(MastodonのTagFeedと同じ)
# - ホームは、返信先の作者がフォローしていない人の返信と、返信先の投稿が手元に無い返信を除く
#   (MastodonのFeedManager#filter_from_homeと同じ)
RSpec.describe 'Replies in timelines', type: :request do
  let!(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:friend) { create(:actor, :remote, domain: 'friend.example') }
  let(:stranger) { create(:actor, :remote, domain: 'stranger.example') }
  let(:stranger_post) { create(:activity_pub_object, :remote, actor: stranger, visibility: 'public') }

  before { create(:follow, :accepted, actor: user, target_actor: friend) }

  def timeline_ids(path, **params)
    get path, params: params, headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('id')
  end

  describe 'the hashtag timeline' do
    let(:tag) { create(:tag, name: 'fediverse') }

    it 'shows a public reply between people the user does not follow, as it does for visitors' do
      reply = create(:activity_pub_object, :remote, actor: create(:actor, :remote), visibility: 'public', tags: [tag],
                                                    in_reply_to_ap_id: stranger_post.ap_id)

      expect(timeline_ids('/api/v1/timelines/tag/fediverse')).to include(reply.id.to_s)
    end

    it 'does not show followers-only posts, even from followed accounts' do
      followers_only = create(:activity_pub_object, :remote, actor: friend, visibility: 'private', tags: [tag])
      public_post = create(:activity_pub_object, :remote, actor: friend, visibility: 'public', tags: [tag])

      ids = timeline_ids('/api/v1/timelines/tag/fediverse')

      expect(ids).to include(public_post.id.to_s)
      expect(ids).not_to include(followers_only.id.to_s)
    end
  end

  describe 'the home timeline' do
    let!(:plain) { feed_post(friend) }

    def feed_post(actor, **attributes)
      status = create(:activity_pub_object, :remote, actor: actor, visibility: 'public', **attributes)
      HomeFeedEntry.create!(sort_id: status.id, object_id: status.id, reblog_id: nil, actor_id: actor.id,
                            created_at: Time.current)
      status
    end

    it 'does not show a reply of a followed account whose reply target is not known here' do
      reply = feed_post(friend, in_reply_to_ap_id: 'https://elsewhere.example/notes/1')

      ids = timeline_ids('/api/v1/timelines/home')

      expect(ids).to include(plain.id.to_s)
      expect(ids).not_to include(reply.id.to_s)
    end

    it 'does not show a reply of a followed account to someone the user does not follow' do
      reply = feed_post(friend, in_reply_to_ap_id: stranger_post.ap_id)

      ids = timeline_ids('/api/v1/timelines/home')

      expect(ids).to include(plain.id.to_s)
      expect(ids).not_to include(reply.id.to_s)
    end
  end
end
