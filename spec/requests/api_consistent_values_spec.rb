# frozen_string_literal: true

require 'rails_helper'

# 真偽値のパラメータ・注目のハッシュタグ・instance の値・週ごとの活動・投票の締切を、
# Mastodonと同じに扱い、v1・v2で同じ値を返す
RSpec.describe 'API values consistent with Mastodon', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true, admin: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'boolean parameters' do
    let!(:followed) { create(:actor, :remote, username: 'teapot_followed') }

    before do
      create(:actor, :remote, username: 'teapot_stranger')
      create(:follow, :accepted, actor: user, target_actor: followed)
    end

    it 'reads following=1 as true in the account search' do
      get '/api/v1/accounts/search', params: { q: 'teapot', following: '1' }, headers: auth

      expect(response.parsed_body.pluck('id')).to eq([followed.id.to_s])
    end

    it 'reads following=1 as true in the search' do
      get '/api/v2/search', params: { q: 'teapot', type: 'accounts', following: '1' }, headers: auth

      expect(response.parsed_body['accounts'].pluck('id')).to eq([followed.id.to_s])
    end
  end

  describe 'POST /api/v1/featured_tags' do
    def featured_tag_names
      user.featured_tags.joins(:tag).pluck('tags.name')
    end

    it 'accepts a name with a leading #' do
      post '/api/v1/featured_tags', params: { name: '#Tea' }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(featured_tag_names).to eq(['tea'])
    end

    it 'features the existing tag when the name is written in full-width letters' do
      tag = Tag.find_or_create_by!(name: 'ruby')

      post '/api/v1/featured_tags', params: { name: 'ｒｕｂｙ' }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(user.featured_tags.pluck(:tag_id)).to eq([tag.id])
    end

    it 'refuses to feature more tags than the advertised maximum' do
      FeaturedTag::LIMIT.times { |i| user.featured_tags.create!(tag: Tag.find_or_create_by!(name: "tag#{i}x")) }

      post '/api/v1/featured_tags', params: { name: 'onemore' }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.featured_tags.count).to eq(FeaturedTag::LIMIT)
    end
  end

  describe 'GET /api/v1/instance/activity' do
    it 'counts the posts of this server and the accounts that posted them' do
      create(:activity_pub_object, :note, actor: user, local: true, published_at: Time.current)
      remote = create(:actor, :remote)
      create(:activity_pub_object, :note, actor: remote, local: false, ap_id: 'https://remote.example.com/notes/1',
                                          published_at: Time.current)

      get '/api/v1/instance/activity'

      expect(response.parsed_body.first).to include('statuses' => '1', 'logins' => '1')
    end
  end

  describe 'instance configuration' do
    def configuration(version)
      get "/api/#{version}/instance"
      response.parsed_body['configuration']
    end

    it 'returns the same limits in v1 and v2' do
      v1 = configuration('v1')
      v2 = configuration('v2')

      expect(v1.dig('accounts', 'max_featured_tags')).to eq(FeaturedTag::LIMIT)
      expect(v2.dig('accounts', 'max_featured_tags')).to eq(FeaturedTag::LIMIT)
      # 補足情報の3項目と代替テキストの長さ(description_limit)は v2 だけが出す(Mastodonと同じ)。自己紹介・表示名・
      # アバターとヘッダーの説明の長さの上限は、Mastodonの v1 には無いが、v1 にも同じ値で出す
      expect(v1['accounts']).to eq(v2['accounts'].except('max_profile_fields', 'profile_field_name_limit',
                                                         'profile_field_value_limit'))
      expect(v1['media_attachments']).to eq(v2['media_attachments'].except('description_limit'))
      expect(v1['polls']).to eq(v2['polls'])
      expect(v1.dig('polls', 'max_expiration')).to eq(Poll::MAX_EXPIRATION.to_i)
    end

    it 'names the administrator as the contact account in v1 as in v2' do
      user

      get '/api/v1/instance'

      expect(response.parsed_body.dig('contact_account', 'id')).to eq(user.id.to_s)
    end

    it 'returns null instead of a placeholder as the VAPID key when none is configured' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(nil)
      allow(Rails.application.credentials).to receive(:dig).and_call_original
      allow(Rails.application.credentials).to receive(:dig).with(:vapid, :public_key).and_return(nil)

      vapid = configuration('v2')['vapid']

      expect(vapid).to have_key('public_key')
      expect(vapid['public_key']).to be_nil
    end
  end

  describe 'poll expiry' do
    def post_poll(expires_in)
      post '/api/v1/statuses', params: { status: 'tea or coffee', poll: { options: %w[Tea Coffee], expires_in: expires_in } },
                               headers: auth
    end

    it 'keeps an expiry longer than a week' do
      post_poll(14.days.to_i)

      expect(response).to be_successful
      expect(Poll.last.expires_at).to be_within(1.minute).of(14.days.from_now)
    end

    it 'accepts the advertised maximum' do
      post_poll(Poll::MAX_EXPIRATION.to_i)

      expect(response).to be_successful
    end

    it 'refuses an expiry beyond the advertised maximum instead of shortening it' do
      post_poll(2.months.to_i)

      expect(response).to have_http_status(:unprocessable_content)
      expect(Poll.count).to eq(0)
    end

    it 'refuses to schedule a poll that could not be published because of its expiry' do
      post '/api/v1/statuses', params: { status: 'tea or coffee', scheduled_at: 1.hour.from_now.iso8601,
                                         poll: { options: %w[Tea Coffee], expires_in: 2.months.to_i } },
                               headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(ScheduledStatus.count).to eq(0)
    end

    it 'refuses an edit that adds a poll with an expiry beyond the maximum and leaves the status as it was' do
      status = create(:activity_pub_object, actor: user, local: true, visibility: 'public', content: 'tea or coffee')
      content = status.reload.content

      put "/api/v1/statuses/#{status.id}", params: { status: 'tea or coffee?',
                                                     poll: { options: %w[Tea Coffee], expires_in: 2.months.to_i } },
                                           headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(status.reload.content).to eq(content)
      expect(status.edited_at).to be_nil
      expect(Poll.count).to eq(0)
    end
  end
end
