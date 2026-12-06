# frozen_string_literal: true

require 'rails_helper'

# ホームのタイムラインを読む処理の重さ。応答をキャッシュに書かず、フィードを読みすぎず、
# ドメインブロックのために既知のアカウントを調べ上げず、最終投稿日を GROUP BY で集計しない
RSpec.describe 'Home timeline read cost', type: :request do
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

  before { create(:follow, :accepted, actor: user, target_actor: friend) }

  def feed_post(actor, **attributes)
    status = create(:activity_pub_object, :remote, actor: actor, **attributes)
    HomeFeedEntry.create!(sort_id: status.id, object_id: status.id, reblog_id: nil, actor_id: actor.id,
                          created_at: Time.current)
    status
  end

  def feed_boost(actor, status)
    reblog = create(:reblog, actor: actor, object: status)
    HomeFeedEntry.create!(sort_id: reblog.timeline_id, object_id: status.id, reblog_id: reblog.id,
                          actor_id: actor.id, created_at: Time.current)
    reblog
  end

  def home_ids(**params)
    get '/api/v1/timelines/home', params: params, headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('id')
  end

  # ブロックの中で流れたSQL
  def queries
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      statements << payload[:sql] unless payload[:name] == 'SCHEMA'
    end
    yield
    statements
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'the response' do
    let(:store) { ActiveSupport::Cache::MemoryStore.new }

    before { allow(Rails).to receive(:cache).and_return(store) }

    it 'shows a favourite made right after the previous request' do
      status = feed_post(friend)
      get '/api/v1/timelines/home', headers: auth
      expect(response.parsed_body.first['favourited']).to be(false)

      Favourite.create!(actor: user, object: status)
      get '/api/v1/timelines/home', headers: auth

      expect(response.parsed_body.first['favourited']).to be(true)
    end

    it 'is not written to the cache' do
      feed_post(friend)

      get '/api/v1/timelines/home', headers: auth

      expect(store.instance_variable_get(:@data).keys.grep(/timeline:home/)).to be_empty
    end
  end

  describe 'reading the feed' do
    it 'loads only a small margin over the requested number of posts' do
      Array.new(130) { feed_post(friend) }
      loaded = 0
      subscriber = ActiveSupport::Notifications.subscribe('instantiation.active_record') do |*, payload|
        loaded += payload[:record_count] if payload[:class_name] == 'ActivityPubObject'
      end

      ids = home_ids(limit: 80)
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(ids.size).to eq(80)
      expect(loaded).to be <= 100
    end

    it 'reads further when hidden posts leave the page short' do
      shown = Array.new(30) { feed_post(friend) }
      Array.new(25) { feed_post(friend, visibility: 'direct') }
      shown += Array.new(10) { feed_post(friend) }

      expect(home_ids(limit: 40)).to eq(shown.map(&:id).sort.reverse)
    end
  end

  describe 'domain blocks' do
    let(:blocked_author) { create(:actor, :remote, domain: 'blocked.example') }
    let(:blocked_booster) { create(:actor, :remote, domain: 'blocked.example') }

    before { create(:domain_block, actor: user, domain: 'blocked.example') }

    it 'hides posts and boosts by accounts of the blocked domain' do
      visible = feed_post(friend)
      feed_post(blocked_author)
      feed_boost(blocked_booster, create(:activity_pub_object, :remote, actor: friend))
      feed_boost(friend, create(:activity_pub_object, :remote, actor: blocked_author))

      expect(home_ids).to eq([visible.id])
    end

    it 'does not look up every known account of the blocked domain' do
      feed_post(friend)
      feed_post(blocked_author)

      # フィードだけで足りる件数を読む(フィードが尽きたときにデータベースから補う分は、ここでは見ない)
      statements = queries { home_ids(limit: 1) }

      expect(statements.grep(/FROM "actors" WHERE "actors"\."domain"/)).to be_empty
    end

    it 'tells the streaming side the same' do
      own = feed_post(blocked_author)
      boosted = create(:activity_pub_object, :remote, actor: friend)
      reblog = feed_boost(blocked_booster, boosted)
      query = TimelineQuery.new(user)

      expect(query.home_feed_item(own.id)).to be_nil
      expect(query.home_feed_item(reblog.timeline_id)).to be_nil
      expect(query.home_feed_includes?(own.id)).to be(false)
      expect(query.home_feed_includes?(boosted.id)).to be(false)

      feed_boost(friend, boosted)
      expect(query.home_feed_includes?(boosted.id)).to be(true)
    end
  end

  describe 'last_status_at' do
    it 'is the date of the newest post of each account, read without GROUP BY' do
      other = create(:actor, :remote, domain: 'other.example')
      create(:follow, :accepted, actor: user, target_actor: other)
      feed_post(friend, published_at: Time.zone.parse('2026-11-20 12:00'))
      feed_post(friend, published_at: Time.zone.parse('2026-11-28 12:00'), object_type: 'Question')
      feed_post(friend, published_at: Time.zone.parse('2026-11-24 12:00'))
      feed_post(other, published_at: Time.zone.parse('2026-11-30 12:00'))

      statements = queries { get '/api/v1/timelines/home', headers: auth }
      dates = response.parsed_body.to_h { |status| [status['account']['id'], status['account']['last_status_at']] }

      expect(dates).to eq(friend.id.to_s => '2026-11-28', other.id.to_s => '2026-11-30')
      expect(statements.grep(/MAX\(.*published_at/i)).to be_present
      expect(statements.grep(/published_at.*GROUP BY/im)).to be_empty
    end
  end
end
