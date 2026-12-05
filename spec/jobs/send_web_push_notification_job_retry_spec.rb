# frozen_string_literal: true

require 'rails_helper'

# プッシュサービスの一時的な失敗では送り直し、購読が無効なら購読を消す。
# プッシュサービスへは実際には接続しない(OutboundHttp.request を差し替える)
RSpec.describe SendWebPushNotificationJob do
  include ActiveJob::TestHelper

  let(:actor) { create(:actor, local: true, note: '') }
  let(:vapid_pem) { OpenSSL::PKey::EC.generate('prime256v1').to_pem }
  let(:client_key) { OpenSSL::PKey::EC.generate('prime256v1') }
  let(:subscription) do
    create(:web_push_subscription, :with_alerts, actor: actor,
                                                 endpoint: 'https://push.example/send/abc',
                                                 p256dh_key: Base64.urlsafe_encode64(client_key.public_key.to_bn.to_s(2)),
                                                 auth_key: Base64.urlsafe_encode64(SecureRandom.random_bytes(16)))
  end
  let!(:notification) { create(:notification, account: actor) }
  let(:arguments) { [subscription.id, 'mention', 'Title', 'Body', { 'notification_id' => notification.id }] }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(Base64.encode64(vapid_pem))
    allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return(Base64.encode64(vapid_pem))
    allow(WebPushDelivery).to receive(:ssrf_safe_url?).and_return(true)
    # 通知を作ったときに積まれたジョブは、この spec の対象でない
    clear_enqueued_jobs
  end

  def push_response(code, headers = {})
    OutboundHttp::Response.new(code: code, message: '', headers: headers, body: '')
  end

  def answer_with(code, headers = {})
    allow(OutboundHttp).to receive(:request).and_return(push_response(code, headers))
  end

  def perform
    described_class.perform_now(*arguments)
  end

  # 積み直されたジョブが実行される時刻までの秒数
  def retry_delay
    enqueued_jobs.last[:at] - Time.current.to_f
  end

  it 'does not retry when the push service accepts the notification' do
    answer_with(201)

    expect { perform }.not_to have_enqueued_job(described_class)
    expect(WebPushSubscription.exists?(subscription.id)).to be true
  end

  [500, 502, 503, 408, 429].each do |code|
    it "retries later with the same arguments when the push service answers #{code}" do
      answer_with(code)

      expect { perform }.to have_enqueued_job(described_class).with(*arguments).at(a_value > Time.current)
      expect(WebPushSubscription.exists?(subscription.id)).to be true
    end
  end

  [Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED, Errno::ECONNRESET, SocketError, EOFError,
   OpenSSL::SSL::SSLError].each do |error_class|
    it "retries later when the connection fails with #{error_class}" do
      allow(OutboundHttp).to receive(:request).and_raise(error_class)

      expect { perform }.to have_enqueued_job(described_class).with(*arguments).at(a_value > Time.current)
      expect(WebPushSubscription.exists?(subscription.id)).to be true
    end
  end

  [404, 410].each do |code|
    it "removes the subscription without retrying when the push service answers #{code}" do
      answer_with(code)

      expect { perform }.not_to have_enqueued_job(described_class)
      expect(WebPushSubscription.exists?(subscription.id)).to be false
    end
  end

  it 'does not retry an error that is not a temporary failure of the push service' do
    allow(OutboundHttp).to receive(:request).and_raise(OutboundHttp::BlockedAddressError, 'private address')

    expect { perform }.not_to have_enqueued_job(described_class)
  end

  it 'does nothing when the subscription was removed before the retry' do
    allow(OutboundHttp).to receive(:request)
    subscription.destroy

    expect { perform }.not_to have_enqueued_job(described_class)
    expect(OutboundHttp).not_to have_received(:request)
  end

  it 'does not send again when the notification was removed before the retry' do
    answer_with(503)

    perform
    notification.destroy
    perform_enqueued_jobs

    expect(OutboundHttp).to have_received(:request).once
    expect(enqueued_jobs).to be_empty
  end

  it 'still sends the first time for a notification without an id' do
    answer_with(201)

    described_class.perform_now(subscription.id, 'mention', 'Title', 'Body', {})

    expect(OutboundHttp).to have_received(:request).once
  end

  it 'keeps retrying a notification without an id' do
    responses = [push_response(503), push_response(201)]
    allow(OutboundHttp).to receive(:request) { responses.shift }

    perform_enqueued_jobs { described_class.perform_now(subscription.id, 'mention', 'Title', 'Body', {}) }

    expect(OutboundHttp).to have_received(:request).twice
  end

  describe 'the wait before a retry' do
    it 'starts at about twice the first wait of Mastodon (Sidekiq) and grows with each attempt' do
      expect(Array.new(20) { described_class.backoff(0) }).to all(be_between(30, 48))
      expect(Array.new(20) { described_class.backoff(4) }).to all(be_between(542, 632))
      expect(described_class.backoff(9)).to be >= 13_152
    end

    it 'waits about half a minute after the first failure' do
      answer_with(503)

      perform

      expect(retry_delay).to be_between(25, 50)
    end

    it 'waits as long as the push service asks with Retry-After in seconds' do
      answer_with(429, 'Retry-After' => '600')

      perform

      expect(retry_delay).to be_within(5).of(600)
    end

    it 'understands Retry-After given as a date' do
      answer_with(503, 'Retry-After' => 20.minutes.from_now.httpdate)

      perform

      expect(retry_delay).to be_within(5).of(1200)
    end

    it 'does not wait longer than an hour even if the push service asks for more' do
      answer_with(429, 'Retry-After' => '86400')

      perform

      expect(retry_delay).to be_within(5).of(3600)
    end

    it 'ignores a Retry-After it cannot read' do
      answer_with(429, 'Retry-After' => 'soon')

      perform

      expect(retry_delay).to be_between(25, 50)
    end
  end

  describe 'giving up' do
    it 'retries ten times, twice as many as Mastodon, and then gives up' do
      answer_with(503)
      allow(Rails.logger).to receive(:error)

      perform_enqueued_jobs { perform }

      expect(OutboundHttp).to have_received(:request).exactly(11).times
      expect(enqueued_jobs).to be_empty
      expect(Rails.logger).to have_received(:error).with(/given up after 11 attempts/)
      expect(WebPushSubscription.exists?(subscription.id)).to be true
    end

    it 'stops retrying once the push service accepts the notification' do
      responses = [push_response(503), push_response(503), push_response(201)]
      allow(OutboundHttp).to receive(:request) { responses.shift }

      perform_enqueued_jobs { perform }

      expect(OutboundHttp).to have_received(:request).exactly(3).times
      expect(enqueued_jobs).to be_empty
    end
  end
end
