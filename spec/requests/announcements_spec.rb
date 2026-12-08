# frozen_string_literal: true

require 'rails_helper'

# サーバから所有者へのお知らせ(GET /api/v1/announcements)。サーバの出来事から作り、
# Mastodonのお知らせの形で返す。Phanpyは本文をHTMLとして描き、Moshidonは id と content を必須にする
RSpec.describe 'Announcements', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:auth) { bearer_headers_for(owner) }

  def announcements
    get '/api/v1/announcements', headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  # 配送に失敗した日を重ね、ending の日に配送を止める
  def stop_delivery_to(domain, ending: Time.current)
    (0...UnavailableServer::FAILURE_DAYS_THRESHOLD).reverse_each do |day|
      travel_to(ending - day.days) { UnavailableServer.record_failure(domain, '503 - unavailable') }
    end
  end

  describe 'GET /api/v1/announcements and dismissing' do
    it 'answers in the shape of a Mastodon announcement without reactions, and dismissing marks it read' do
      stop_delivery_to('down.example')

      body = announcements
      expect(body.size).to eq(1)
      expect(body.first).to include('id' => a_string_matching(/\A\d+\z/), 'starts_at' => nil, 'ends_at' => nil,
                                    'all_day' => false, 'read' => false, 'reactions_allowed' => false,
                                    'mentions' => [], 'statuses' => [], 'tags' => [], 'emojis' => [], 'reactions' => [])
      expect(body.first['content']).to start_with('<p>次のサーバへの配送を止めました。')
        .and include('<p>down.example(最後の失敗: 503 - unavailable)</p>')

      # 既読にした時刻を、お知らせの更新として見せない(Phanpyは更新の時刻を並べて出す)
      travel_to(1.hour.from_now) { post "/api/v1/announcements/#{body.first['id']}/dismiss", headers: auth }

      expect(response.body).to eq('{}')
      expect(announcements.first).to include('id' => body.first['id'], 'read' => true, 'updated_at' => body.first['updated_at'])
    end

    it 'keeps what each account has read apart' do
      stop_delivery_to('down.example')
      id = announcements.first['id']
      other = create(:actor, username: 'other', local: true)

      post "/api/v1/announcements/#{id}/dismiss", headers: bearer_headers_for(other)

      expect(announcements.first['read']).to be(false)
    end

    it 'answers 404 for an announcement that does not exist' do
      post '/api/v1/announcements/0/dismiss', headers: auth

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body['error']).to eq('Record not found')
    end

    it 'refuses reactions as Mastodon does when they are turned off' do
      stop_delivery_to('down.example')
      id = announcements.first['id']

      put "/api/v1/announcements/#{id}/reactions/%F0%9F%91%8D", headers: auth
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body['error']).to eq('Emoji reactions are currently not supported on this server')

      delete "/api/v1/announcements/#{id}/reactions/%F0%9F%91%8D", headers: auth
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe 'stopping delivery to a server' do
    it 'tells once when delivery stops, and takes it back when the server answers again' do
      stop_delivery_to('down.example')
      UnavailableServer.record_failure('down.example', '503 - unavailable')

      expect(announcements.size).to eq(1)

      UnavailableServer.record_success('down.example')

      expect(announcements).to be_empty
    end

    it 'says nothing about failures that have not stopped delivery yet' do
      UnavailableServer.record_failure('flaky.example', '503 - unavailable')
      UnavailableServer.record_success('flaky.example')

      expect(announcements).to be_empty
    end

    # 入れる前から止めていたサーバを、入れたあとの失敗でまとめて知らせない
    it 'does not tell about a server that was stopped already' do
      create(:unavailable_server, :stopped, domain: 'gone.example')

      UnavailableServer.record_failure('gone.example', '503 - unavailable')

      expect(announcements).to be_empty
    end

    it 'mentions that a subscribed relay on the server no longer gets posts' do
      create(:relay, :accepted, inbox_url: 'https://relay.example/inbox')

      stop_delivery_to('relay.example')

      expect(announcements.first['content']).to include('購読中のリレー(relay.example)にも')
    end

    # 1回の配送で、いくつものサーバが同じ日に止まることがある。止めたサーバの数だけお知らせを並べない
    it 'puts the servers stopped on the same day into one announcement, unread again when one is added' do
      noon = Time.zone.parse('2026-12-01 12:00')
      stop_delivery_to('one.example', ending: noon)
      id = announcements.first['id']
      post "/api/v1/announcements/#{id}/dismiss", headers: auth

      stop_delivery_to('two.example', ending: noon + 1.hour)

      body = announcements
      expect(body.size).to eq(1)
      expect(body.first).to include('id' => id, 'read' => false)
      expect(body.first['content'])
        .to include('<p>one.example(最後の失敗: 503 - unavailable)<br>two.example(最後の失敗: 503 - unavailable)</p>')
    end

    it 'drops a server that answers again from the announcement, and takes it back when none is left' do
      noon = Time.zone.parse('2026-12-01 12:00')
      stop_delivery_to('one.example', ending: noon)
      stop_delivery_to('two.example', ending: noon)

      UnavailableServer.record_success('one.example')

      content = announcements.sole['content']
      expect(content).to include('<p>two.example(')
      expect(content).not_to include('one.example')

      UnavailableServer.record_success('two.example')

      expect(announcements).to be_empty
    end

    it 'tells about servers stopped on different days apart' do
      noon = Time.zone.parse('2026-12-01 12:00')
      stop_delivery_to('one.example', ending: noon - 1.day)
      stop_delivery_to('two.example', ending: noon)

      expect(announcements.pluck('content')).to contain_exactly(a_string_including('one.example'), a_string_including('two.example'))
    end
  end

  describe 'relays' do
    it 'tells about a relay that has not answered for days, once, until it answers' do
      waiting = create(:relay, :pending, inbox_url: 'https://waiting.example/inbox', followed_at: 4.days.ago)
      create(:relay, :pending, inbox_url: 'https://new.example/inbox', followed_at: 1.day.ago)

      2.times { RefreshAnnouncementsJob.perform_now }

      body = announcements
      expect(body.size).to eq(1)
      expect(body.first['content']).to include('waiting.example に購読を申し込んでから3日')

      waiting.accept_on_relayed_activity!

      expect(announcements).to be_empty
    end

    # 毎日の見直しで、残す期間のあいだ出し、消したあとは同じ申し込みについて出し直さない
    it 'keeps telling about a relay that has not answered for the period, and not again after that' do
      start = Time.current.change(usec: 0)
      create(:relay, :pending, inbox_url: 'https://waiting.example/inbox',
                               followed_at: start - Announcement::RELAY_UNANSWERED_AFTER)

      shown = (0..20).map do |day|
        travel_to(start + day.days) do
          RefreshAnnouncementsJob.perform_now
          Announcement.published.count
        end
      end

      expect(shown).to eq(([1] * 15) + ([0] * 6))
    end

    it 'takes back what it told about a relay when the relay is removed' do
      relay = create(:relay, :pending, inbox_url: 'https://waiting.example/inbox', followed_at: 4.days.ago)
      RefreshAnnouncementsJob.perform_now
      expect(announcements.size).to eq(1)
      allow(ActivitySender).to receive(:new)
        .and_return(instance_double(ActivitySender, send_activity: { success: true, code: 202 }))

      DestroyRelayJob.perform_now(relay.id)

      expect(announcements).to be_empty
    end
  end

  describe 'removing a push subscription' do
    it 'names the app, with its name escaped, when the push service asks to unsubscribe' do
      application = Doorkeeper::Application.create!(name: '<b>Pushy</b>', redirect_uri: 'https://app.example/callback',
                                                    confidential: false)
      token = Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'push')
      subscription = create(:web_push_subscription, actor: owner, access_token: token)

      delete URI.parse(subscription.unsubscribe_url).path

      content = announcements.first['content']
      expect(content).to include('&lt;b&gt;Pushy&lt;/b&gt; のプッシュ通知の購読を外しました。送り先(push.example)')
      expect(content).not_to include('<b>')
    end
  end

  it 'removes announcements, read ones included, after they have been kept for their period' do
    stop_delivery_to('old.example', ending: 15.days.ago)
    post "/api/v1/announcements/#{announcements.first['id']}/dismiss", headers: auth
    stop_delivery_to('recent.example')

    RefreshAnnouncementsJob.perform_now

    expect(announcements.pluck('content')).to contain_exactly(a_string_including('recent.example'))
  end
end
