# frozen_string_literal: true

require 'rails_helper'

# フィルタを投稿に当てる。一致はStatusのfilteredで伝え、hideのフィルタに一致した投稿は、
# フィルタの文脈の一覧と通知から外す
RSpec.describe 'Applying filters to statuses', type: :request do
  let!(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:friend) { create(:actor, :remote) }

  def create_filter(keyword, action:, context:, expires_at: nil)
    filter = Filter.create!(actor: user, title: "About #{keyword}", context: context, filter_action: action,
                            expires_at: expires_at)
    filter.filter_keywords.create!(keyword: keyword, whole_word: false)
    filter
  end

  def post_by(actor, content, **attributes)
    traits = actor.local? ? [] : [:remote]
    create(:activity_pub_object, *traits, actor: actor, content: "<p>#{content}</p>", **attributes)
  end

  def listed_ids
    response.parsed_body.pluck('id')
  end

  describe 'the filtered attribute' do
    let!(:status) { post_by(friend, 'A Spoiler for the finale') }

    it 'describes the matching filter like a Mastodon FilterResult' do
      filter = create_filter('spoiler', action: 'warn', context: %w[home public])

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['filtered']).to eq(
        [{ 'filter' => { 'id' => filter.id.to_s, 'title' => 'About spoiler', 'context' => %w[home public],
                         'expires_at' => nil, 'filter_action' => 'warn' },
           'keyword_matches' => ['Spoiler'], 'status_matches' => nil }]
      )
    end

    it 'lists a post added to a filter in status_matches' do
      filter = Filter.create!(actor: user, title: 'Hidden posts', context: %w[home], filter_action: 'warn')
      filter.filter_statuses.create!(status_id: status.id)

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['filtered'].first).to include('keyword_matches' => nil,
                                                                'status_matches' => [status.id.to_s])
    end

    it 'is empty for an expired filter' do
      create_filter('spoiler', action: 'warn', context: %w[home], expires_at: 1.minute.ago)

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['filtered']).to eq([])
    end

    it 'is empty without a token' do
      create_filter('spoiler', action: 'warn', context: %w[home])

      get "/api/v1/statuses/#{status.id}"

      expect(response.parsed_body['filtered']).to eq([])
    end

    it 'is set on a boost and on the boosted post in the home timeline' do
      create_filter('spoiler', action: 'warn', context: %w[home])
      create(:follow, :accepted, actor: user, target_actor: friend)
      reblog = create(:reblog, actor: friend, object: post_by(create(:actor, :remote), 'Another spoiler'))
      HomeFeedEntry.create!(sort_id: reblog.timeline_id, object_id: reblog.object.id, reblog_id: reblog.id,
                            actor_id: friend.id, created_at: Time.current)

      get '/api/v1/timelines/home', headers: auth
      item = response.parsed_body.first

      expect(item['filtered'].pluck('keyword_matches')).to eq([['spoiler']])
      expect(item['reblog']['filtered'].pluck('keyword_matches')).to eq([['spoiler']])
    end

    it 'is set on a quoted post' do
      create_filter('spoiler', action: 'warn', context: %w[home])
      quoting = post_by(friend, 'Look at this')
      create(:quote_post, actor: friend, object: quoting, quoted_object: status)

      get "/api/v1/statuses/#{quoting.id}", headers: auth

      expect(response.parsed_body['filtered']).to eq([])
      expect(response.parsed_body.dig('quote', 'quoted_status', 'filtered').size).to eq(1)
    end
  end

  describe 'a hide filter' do
    let!(:plain) { post_by(friend, 'A calm morning') }
    let!(:matching) { post_by(friend, 'A spoiler for the finale') }

    it 'removes matching posts from the home timeline' do
      create_filter('spoiler', action: 'hide', context: %w[home])
      create(:follow, :accepted, actor: user, target_actor: friend)
      [plain, matching].each { |status| HomeFeedManager.add_status(status) }

      get '/api/v1/timelines/home', headers: auth

      expect(listed_ids).to eq([plain.id.to_s])
    end

    it 'removes a boost of a matching post from the home timeline' do
      create_filter('spoiler', action: 'hide', context: %w[home])
      create(:follow, :accepted, actor: user, target_actor: friend)
      reblog = create(:reblog, actor: friend, object: post_by(create(:actor, :remote), 'Another spoiler'))
      HomeFeedManager.add_status(plain)
      HomeFeedEntry.create!(sort_id: reblog.timeline_id, object_id: reblog.object.id, reblog_id: reblog.id,
                            actor_id: friend.id, created_at: Time.current)

      get '/api/v1/timelines/home', headers: auth

      expect(listed_ids).to eq([plain.id.to_s])
    end

    it 'keeps the paging links based on the posts before removal' do
      create_filter('spoiler', action: 'hide', context: %w[public])
      newest = post_by(friend, 'The newest spoiler')

      get '/api/v1/timelines/public', params: { limit: 2 }, headers: auth

      expect(listed_ids).to eq([])
      expect(response.headers['Link']).to include("max_id=#{matching.id}", "min_id=#{newest.id}")
    end

    it 'keeps the paging links of the home timeline based on the posts before removal' do
      create_filter('spoiler', action: 'hide', context: %w[home])
      create(:follow, :accepted, actor: user, target_actor: friend)
      newest = post_by(friend, 'The newest spoiler')
      [matching, newest].each { |status| HomeFeedManager.add_status(status) }

      get '/api/v1/timelines/home', params: { limit: 2 }, headers: auth

      expect(listed_ids).to eq([])
      expect(response.headers['Link']).to include("max_id=#{matching.id}")
    end

    it 'removes matching posts from the public and hashtag timelines' do
      create_filter('spoiler', action: 'hide', context: %w[public])
      tag = create(:tag, name: 'finale')
      [plain, matching].each { |status| create(:object_tag, object: status, tag: tag) }

      get '/api/v1/timelines/public', headers: auth
      public_ids = listed_ids
      get '/api/v1/timelines/tag/finale', headers: auth

      expect(public_ids).to eq([plain.id.to_s])
      expect(listed_ids).to eq([plain.id.to_s])
    end

    it 'removes matching posts from a list timeline when the filter covers home' do
      create_filter('spoiler', action: 'hide', context: %w[home])
      list = create(:list, actor: user)
      create(:list_membership, list: list, actor: friend)

      get "/api/v1/timelines/list/#{list.id}", headers: auth

      expect(listed_ids).to eq([plain.id.to_s])
    end

    it "removes matching posts from an account's posts" do
      create_filter('spoiler', action: 'hide', context: %w[account])

      get "/api/v1/accounts/#{friend.id}/statuses", headers: auth

      expect(listed_ids).to eq([plain.id.to_s])
    end

    it 'removes matching posts from a thread but still shows the opened post' do
      create_filter('spoiler', action: 'hide', context: %w[thread])
      reply = post_by(friend, 'No spoiler here? Yes, a spoiler', in_reply_to_ap_id: plain.ap_id)
      calm_reply = post_by(friend, 'Good morning', in_reply_to_ap_id: plain.ap_id)

      get "/api/v1/statuses/#{plain.id}/context", headers: auth
      descendant_ids = response.parsed_body['descendants'].pluck('id')
      get "/api/v1/statuses/#{reply.id}", headers: auth

      expect(descendant_ids).to eq([calm_reply.id.to_s])
      expect(response.parsed_body['filtered'].size).to eq(1)
    end

    it 'keeps matching posts where the filter does not cover the context' do
      create_filter('spoiler', action: 'hide', context: %w[notifications])

      get '/api/v1/timelines/public', headers: auth

      expect(listed_ids).to eq([matching.id.to_s, plain.id.to_s])
      expect(response.parsed_body.first['filtered'].first.dig('filter', 'filter_action')).to eq('hide')
    end

    it 'keeps matching posts when the filter has expired' do
      create_filter('spoiler', action: 'hide', context: %w[public], expires_at: 1.minute.ago)

      get '/api/v1/timelines/public', headers: auth

      expect(listed_ids).to eq([matching.id.to_s, plain.id.to_s])
    end

    it 'keeps posts that only match a warn filter' do
      create_filter('spoiler', action: 'warn', context: %w[public])

      get '/api/v1/timelines/public', headers: auth

      expect(listed_ids).to eq([matching.id.to_s, plain.id.to_s])
    end

    it "keeps the user's own matching posts" do
      create_filter('spoiler', action: 'hide', context: %w[public])
      own = post_by(user, 'My own spoiler')

      get '/api/v1/timelines/public', headers: auth

      expect(listed_ids).to eq([own.id.to_s, plain.id.to_s])
    end

    it "does not apply to another account's request" do
      create_filter('spoiler', action: 'hide', context: %w[public])

      get '/api/v1/timelines/public'

      expect(listed_ids).to eq([matching.id.to_s, plain.id.to_s])
    end
  end

  describe 'notifications with a hide filter' do
    let!(:calm) do
      create(:notification, account: user, from_account: friend, notification_type: 'mention',
                            activity_id: post_by(friend, 'Hello there').id.to_s)
    end
    let!(:noisy) do
      create(:notification, account: user, from_account: friend, notification_type: 'mention',
                            activity_id: post_by(friend, 'Hello, a spoiler').id.to_s)
    end
    let!(:follow) { create(:notification, :follow_notification, account: user, from_account: friend) }

    it 'removes notifications about matching posts from the list' do
      create_filter('spoiler', action: 'hide', context: %w[notifications])

      get '/api/v1/notifications', headers: auth

      expect(listed_ids).to eq([follow.id.to_s, calm.id.to_s])
    end

    it 'keeps them when the filter does not cover notifications' do
      create_filter('spoiler', action: 'hide', context: %w[home])

      get '/api/v1/notifications', headers: auth

      expect(listed_ids).to eq([follow.id.to_s, noisy.id.to_s, calm.id.to_s])
      expect(response.parsed_body[1].dig('status', 'filtered').size).to eq(1)
    end

    it 'keeps the notification the read marker points at' do
      create_filter('spoiler', action: 'hide', context: %w[notifications])
      Marker.create!(actor: user, timeline: 'notifications', last_read_id: noisy.id.to_s, version: 1)

      get '/api/v1/notifications', headers: auth

      expect(listed_ids).to eq([follow.id.to_s, noisy.id.to_s, calm.id.to_s])
    end

    it 'keeps a notification about a matching post of the user' do
      create_filter('spoiler', action: 'hide', context: %w[notifications])
      favourite = create(:notification, account: user, from_account: friend, notification_type: 'favourite',
                                        activity_id: post_by(user, 'My spoiler').id.to_s)

      get '/api/v1/notifications', headers: auth

      expect(listed_ids).to eq([favourite.id.to_s, follow.id.to_s, calm.id.to_s])
    end

    it 'removes them from the grouped list' do
      create_filter('spoiler', action: 'hide', context: %w[notifications])

      get '/api/v2/notifications', headers: auth
      body = response.parsed_body

      expect(body['notification_groups'].pluck('most_recent_notification_id')).to eq([follow.id.to_s, calm.id.to_s])
      expect(body['statuses'].pluck('id')).to eq([calm.activity_id])
    end

    it 'does not count them toward the page of the grouped list' do
      create_filter('spoiler', action: 'hide', context: %w[notifications])

      get '/api/v2/notifications', params: { limit: 2 }, headers: auth

      expect(response.parsed_body['notification_groups'].pluck('most_recent_notification_id'))
        .to eq([follow.id.to_s, calm.id.to_s])
    end

    it 'still links to the next page of the grouped list when every notification read was removed' do
      create_filter('spoiler', action: 'hide', context: %w[notifications])
      hidden = Array.new(5) do |index|
        create(:notification, account: user, from_account: friend, notification_type: 'mention',
                              activity_id: post_by(friend, "Spoiler number #{index}").id.to_s)
      end

      get '/api/v2/notifications', params: { limit: 1 }, headers: auth

      expect(response.parsed_body['notification_groups']).to eq([])
      expect(response.headers['Link']).to include("max_id=#{hidden.first.id}", 'rel="next"')
      expect(response.headers['Link']).not_to include('rel="prev"')
    end
  end

  describe 'a blur filter' do
    let!(:plain) { post_by(friend, 'A calm morning') }
    let!(:matching) { post_by(friend, 'A spoiler for the finale') }

    it 'is accepted from the API and keeps matching posts, marked with the blur action' do
      post '/api/v2/filters', headers: auth.merge('Content-Type' => 'application/json'),
                              params: { title: 'Spoilers', context: %w[public], filter_action: 'blur',
                                        keywords_attributes: [{ keyword: 'spoiler' }] }.to_json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['filter_action']).to eq('blur')

      get '/api/v1/timelines/public', headers: auth

      expect(listed_ids).to eq([matching.id.to_s, plain.id.to_s])
      expect(response.parsed_body.first['filtered'].first.dig('filter', 'filter_action')).to eq('blur')
      expect(response.parsed_body.last['filtered']).to eq([])
    end
  end
end
