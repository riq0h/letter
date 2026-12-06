# frozen_string_literal: true

require 'rails_helper'

# アカウントの投稿一覧の絞り込み(pinned・tagged・only_media・exclude_replies・exclude_reblogs)。
# MastodonのAccountStatusesFilterと同じ結果になる
RSpec.describe 'Account statuses filters', type: :request do
  let(:owner) { create(:actor) }
  let(:auth) do
    application = Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
    access_token = Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application,
                                                   scopes: 'read', expires_in: 2.hours)
    { 'Authorization' => "Bearer #{access_token.token}" }
  end
  let(:stranger) { create(:actor, :remote) }

  def statuses_ids(params = {})
    get "/api/v1/accounts/#{owner.id}/statuses", params: params, headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('id')
  end

  def post_by(actor = owner, *traits, **attributes)
    create(:activity_pub_object, :note, *traits, actor: actor, **attributes)
  end

  def tag_status(status, name)
    create(:object_tag, object: status, tag: Tag.find_by(name: name) || create(:tag, name: name))
    status
  end

  describe 'tagged' do
    let!(:photo_post) { tag_status(post_by, 'photo') }
    let!(:plain_post) { post_by }

    it 'returns only the posts with the featured tag, whatever its case' do
      expect(statuses_ids(tagged: 'Photo')).to eq([photo_post.id.to_s])
    end

    it 'returns nothing for a tag this server does not know' do
      expect(statuses_ids(tagged: 'unknown')).to be_empty
    end

    it 'does not mix in boosts' do
      Reblog.create!(actor: owner, object: tag_status(post_by(stranger, :remote), 'photo'))

      expect(statuses_ids(tagged: 'photo')).to eq([photo_post.id.to_s])
      expect(statuses_ids).to include(plain_post.id.to_s, photo_post.id.to_s)
    end

    it 'keeps the page position' do
      newer_photo_post = tag_status(post_by, 'photo')

      expect(statuses_ids(tagged: 'photo', max_id: newer_photo_post.id)).to eq([photo_post.id.to_s])
    end
  end

  describe 'exclude_replies' do
    let!(:thread_start) { post_by }
    let!(:thread_continuation) { post_by(in_reply_to_ap_id: thread_start.ap_id) }
    let!(:thread_third) { post_by(in_reply_to_ap_id: thread_continuation.ap_id) }
    let!(:reply_to_other) { post_by(in_reply_to_ap_id: post_by(stranger, :remote).ap_id) }
    let!(:follow_up_to_other) { post_by(in_reply_to_ap_id: reply_to_other.ap_id) }
    let!(:reply_to_unknown) { post_by(in_reply_to_ap_id: 'https://elsewhere.example/notes/1') }
    let!(:follow_up_to_unknown) { post_by(in_reply_to_ap_id: reply_to_unknown.ap_id) }

    def ids_of(*statuses)
      statuses.map { |status| status.id.to_s }
    end

    it 'keeps the own thread at every depth, and no other reply' do
      expect(statuses_ids(exclude_replies: 'true')).to eq(ids_of(thread_third, thread_continuation, thread_start))
    end

    it 'drops the own follow-up to a reply to someone else' do
      expect(statuses_ids(exclude_replies: 'true')).not_to include(follow_up_to_other.id.to_s)
    end

    it 'drops the own follow-up to a reply whose parent is not on this server' do
      expect(statuses_ids(exclude_replies: 'true')).not_to include(follow_up_to_unknown.id.to_s)
    end

    it 'applies to the pinned posts too' do
      create(:pinned_status, actor: owner, object: thread_third, position: 0)
      create(:pinned_status, actor: owner, object: follow_up_to_other, position: 1)

      expect(statuses_ids(pinned: 'true', exclude_replies: 'true')).to eq(ids_of(thread_third))
    end

    it 'keeps a thread longer than the depth it traces back' do
      stub_const('ActivityPubObject::SELF_THREAD_DEPTH_LIMIT', 2)
      thread_fourth = post_by(in_reply_to_ap_id: thread_third.ap_id)

      expect(statuses_ids(exclude_replies: 'true')).to include(thread_fourth.id.to_s, thread_third.id.to_s)
    end

    it 'stops tracing replies that point at each other' do
      first_url = "#{owner.ap_id}/posts/loop-1"
      second_url = "#{owner.ap_id}/posts/loop-2"
      post_by(ap_id: first_url, in_reply_to_ap_id: second_url)
      post_by(ap_id: second_url, in_reply_to_ap_id: first_url)

      expect(statuses_ids(exclude_replies: 'true')).to include(thread_start.id.to_s)
    end

    it 'shows every reply when the flag is false' do
      expect(statuses_ids(exclude_replies: 'false'))
        .to include(reply_to_other.id.to_s, follow_up_to_other.id.to_s, reply_to_unknown.id.to_s, follow_up_to_unknown.id.to_s)
    end
  end

  describe 'only_media' do
    let!(:media_post) { post_by.tap { |status| create(:media_attachment, object: status, actor: owner) } }
    let!(:text_post) { post_by }

    it 'reads 1 as true, like the other boolean parameters of Mastodon' do
      expect(statuses_ids(only_media: '1')).to eq([media_post.id.to_s])
    end

    it 'reads 0 as false' do
      expect(statuses_ids(only_media: '0')).to include(media_post.id.to_s, text_post.id.to_s)
    end

    it 'lists a post with several attachments once' do
      create(:media_attachment, object: media_post, actor: owner)

      expect(statuses_ids(only_media: 'true')).to eq([media_post.id.to_s])
    end
  end

  describe 'pinned' do
    let!(:unpinned_older_post) { post_by }
    let!(:pinned_photo) { tag_status(post_by, 'photo') }
    let!(:pinned_plain) { post_by }

    before do
      create(:pinned_status, actor: owner, object: pinned_photo, position: 0)
      create(:pinned_status, actor: owner, object: pinned_plain, position: 1)
      tag_status(post_by, 'photo')
    end

    it 'applies the other filters to the pinned posts' do
      expect(statuses_ids(pinned: 'true')).to eq([pinned_plain.id.to_s, pinned_photo.id.to_s])
      expect(statuses_ids(pinned: 'true', tagged: 'photo')).to eq([pinned_photo.id.to_s])
    end

    it 'pages the pinned posts by the id of the posts' do
      expect(statuses_ids(pinned: '1', max_id: pinned_plain.id)).to eq([pinned_photo.id.to_s])
      expect(statuses_ids(max_id: pinned_plain.id)).to eq([pinned_photo.id.to_s, unpinned_older_post.id.to_s])
    end
  end
end
