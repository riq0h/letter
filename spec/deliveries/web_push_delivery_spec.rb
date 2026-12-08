# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WebPushDelivery do
  let(:actor) { create(:actor, local: true, note: '') }
  let(:remote_actor) { create(:actor, :remote, note: '') }
  let(:status) { create(:activity_pub_object, actor: remote_actor) }
  let(:subscription) { create(:web_push_subscription, :with_alerts, actor: actor) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return('test_public_key')
    allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return('test_private_key')
    allow(Rails.logger).to receive(:warn)
    allow(Rails.logger).to receive(:error)
  end

  describe '.deliver_to_actor' do
    context 'when actor has web push subscriptions' do
      before do
        actor.web_push_subscriptions << subscription
      end

      it 'queues notification jobs for active subscriptions' do
        expect { described_class.deliver_to_actor(actor, 'mention', 'Test Title', 'Test Body') }
          .to have_enqueued_job(SendWebPushNotificationJob).with(subscription.id, 'mention', 'Test Title', 'Test Body', {})
      end

      it 'skips subscriptions that should not send alerts' do
        # デフォルトのアラート設定では、mentionはtrue、でもテストでは無効にする
        subscription.alerts = subscription.alerts.merge('mention' => false)
        subscription.save!
        expect(SendWebPushNotificationJob).not_to receive(:perform_later)

        described_class.deliver_to_actor(actor, 'mention', 'Test Title', 'Test Body')
      end
    end

    context 'when the access token of a subscription is no longer valid' do
      it 'removes the subscription instead of sending to it' do
        subscription.access_token.revoke

        expect(SendWebPushNotificationJob).not_to receive(:perform_later)
        described_class.deliver_to_actor(actor, 'mention', 'Test Title', 'Test Body')

        expect(WebPushSubscription.exists?(subscription.id)).to be false
      end
    end

    context 'when the subscription limits who can notify' do
      let(:local_status) { create(:activity_pub_object, actor: remote_actor, content: 'Hi') }

      before do
        subscription.policy = 'follower'
        subscription.save!
      end

      it 'applies the limit to mentions as well' do
        expect(SendWebPushNotificationJob).not_to receive(:perform_later)

        described_class.deliver_mention_notification(local_status, actor, 1)
      end

      it 'sends when the sender is a follower, without passing the sender to the job' do
        create(:follow, actor: remote_actor, target_actor: actor, accepted: true)
        expect(SendWebPushNotificationJob).to receive(:perform_later)
          .with(subscription.id, 'mention', String, 'Hi', hash_excluding(:from_actor))

        described_class.deliver_mention_notification(local_status, actor, 1)
      end
    end

    context 'when actor has no subscriptions' do
      it 'does not queue any jobs' do
        expect(SendWebPushNotificationJob).not_to receive(:perform_later)

        described_class.deliver_to_actor(actor, 'mention', 'Test Title', 'Test Body')
      end
    end

    context 'when actor is nil' do
      it 'returns early without error' do
        expect(SendWebPushNotificationJob).not_to receive(:perform_later)

        described_class.deliver_to_actor(nil, 'mention', 'Test Title', 'Test Body')
      end
    end
  end

  describe '.deliver_to_subscription' do
    let(:payload) { { 'title' => 'Test', 'body' => 'Body', 'data' => { 'url' => 'http://example.com' } } }

    before do
      allow(subscription).to receive(:push_payload).and_return(payload)
    end

    context 'when VAPID keys are configured' do
      it 'handles general errors without destroying subscription' do
        # 事前検証を通す
        allow(described_class).to receive(:valid_webpush_keys?).and_return(true)
        allow(described_class).to receive(:perform_webpush_send).and_raise(StandardError, 'Network error')
        expect(subscription).not_to receive(:destroy)
        expect(Rails.logger).to receive(:error).with(/Push notification failed/)

        result = described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')

        expect(result).to be false
      end
    end

    context 'when VAPID keys are not configured' do
      before do
        allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(nil)
        allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return(nil)
      end

      it 'returns false without sending notification' do
        expect(AesgcmEncryption).not_to receive(:encrypt)

        result = described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')

        expect(result).to be false
      end
    end
  end

  describe 'notification type specific methods' do
    let(:local_status) { create(:activity_pub_object, actor: actor, content: 'Test content') }
    let(:favourite) { instance_double(Favourite, object: local_status, actor: remote_actor) }
    let(:reblog) { instance_double(Reblog, object: local_status, actor: remote_actor) }
    let(:base_url) { Rails.application.config.activitypub.base_url }

    # 通知を受け取る側の購読を用意しておく
    before { subscription }

    def enqueue_push(type, title, body, options)
      have_enqueued_job(SendWebPushNotificationJob).with(subscription.id, type, title, body, options).exactly(:once)
    end

    describe '.deliver_follow_notification' do
      it 'queues a follow notification that opens the profile of the follower' do
        expect { described_class.deliver_follow_notification(remote_actor, actor) }
          .to enqueue_push('follow', "#{remote_actor.display_name_or_username}さんがあなたをフォローしました", '',
                           { notification_id: nil, url: "#{base_url}/@#{remote_actor.username}",
                             icon_actor_id: remote_actor.id })
      end
    end

    describe '.deliver_mention_notification' do
      it 'queues a mention notification that opens the post' do
        expect { described_class.deliver_mention_notification(local_status, actor, 123) }
          .to enqueue_push('mention', "#{local_status.actor.display_name_or_username}さんからメンション", 'Test content',
                           { notification_id: 123, url: local_status.ap_id, icon_actor_id: local_status.actor.id })
      end
    end

    describe '.deliver_favourite_notification' do
      it 'queues a favourite notification for the owner of the post' do
        expect { described_class.deliver_favourite_notification(favourite, 456) }
          .to enqueue_push('favourite', "#{remote_actor.display_name_or_username}さんがいいねしました", 'Test content',
                           { notification_id: 456, url: local_status.ap_id, icon_actor_id: remote_actor.id })
      end
    end

    describe '.deliver_reblog_notification' do
      it 'queues a reblog notification for the owner of the post' do
        expect { described_class.deliver_reblog_notification(reblog, 789) }
          .to enqueue_push('reblog', "#{remote_actor.display_name_or_username}さんがリブログしました", 'Test content',
                           { notification_id: 789, url: local_status.ap_id, icon_actor_id: remote_actor.id })
      end
    end

    describe '.deliver_follow_request_notification' do
      it 'queues a follow request notification that opens the profile of the requester' do
        expect { described_class.deliver_follow_request_notification(remote_actor, actor, 101) }
          .to enqueue_push('follow_request', "#{remote_actor.display_name_or_username}さんからフォローリクエスト", '',
                           { notification_id: 101, url: "#{base_url}/@#{remote_actor.username}",
                             icon_actor_id: remote_actor.id })
      end
    end

    describe '.deliver_poll_notification' do
      it 'queues a notification that the poll has ended' do
        expect { described_class.deliver_poll_notification(local_status, actor, 202) }
          .to enqueue_push('poll', '投票が終了しました', 'Test content',
                           { notification_id: 202, url: local_status.ap_id, icon_actor_id: local_status.actor.id })
      end
    end

    describe '.deliver_status_notification' do
      it 'queues a notification about a new post' do
        expect { described_class.deliver_status_notification(local_status, actor, 303) }
          .to enqueue_push('status', "#{local_status.actor.display_name_or_username}さんが投稿しました", 'Test content',
                           { notification_id: 303, url: local_status.ap_id, icon_actor_id: local_status.actor.id })
      end
    end

    describe '.deliver_update_notification' do
      it 'queues a notification about an edited post' do
        expect { described_class.deliver_update_notification(local_status, actor, 404) }
          .to enqueue_push('update', "#{local_status.actor.display_name_or_username}さんが投稿を編集しました", 'Test content',
                           { notification_id: 404, url: local_status.ap_id, icon_actor_id: local_status.actor.id })
      end
    end
  end

  describe '.strip_tags' do
    it 'removes HTML tags from content' do
      html = '<p>Hello <strong>world</strong>!</p>'

      result = described_class.send(:strip_tags, html)

      expect(result).to eq('Hello world!')
    end

    it 'truncates long content to the same length as Mastodon' do
      long_text = 'a' * 200

      result = described_class.send(:strip_tags, long_text)

      expect(result.length).to eq(140)
    end

    it 'handles blank content' do
      expect(described_class.send(:strip_tags, '')).to eq('')
      expect(described_class.send(:strip_tags, nil)).to eq('')
    end

    it 'turns character references back into characters' do
      html = '<p>Tom &amp; Jerry &lt;3&nbsp;&#39;cats&#39;</p>'

      expect(described_class.send(:strip_tags, html)).to eq("Tom & Jerry <3\u00A0'cats'")
    end

    it 'cuts after turning references back, so that no reference is cut in the middle' do
      html = "<p>#{'a' * 135}&amp;&amp;&amp;&amp;&amp;&amp;&amp;&amp;</p>"

      result = described_class.send(:strip_tags, html)

      expect(result).to eq("#{'a' * 135}&&...")
    end
  end

  describe 'the body of notifications about a post with a content warning' do
    let(:status) do
      create(:activity_pub_object, actor: remote_actor, summary: 'Spoilers &amp; more', content: '<p>The ending</p>')
    end

    it 'shows the content warning instead of the hidden text, as Mastodon does' do
      expect { described_class.deliver_mention_notification(status, actor, 1) }
        .to have_enqueued_job(SendWebPushNotificationJob)
        .with(subscription.id, 'mention', String, 'Spoilers & more', hash_including(url: status.ap_id))
    end

    it 'does the same for favourites of an own post' do
      own = create(:activity_pub_object, actor: actor, summary: 'Food', content: 'Lunch photo')
      favourite = instance_double(Favourite, object: own, actor: remote_actor)

      expect { described_class.deliver_favourite_notification(favourite, 1) }
        .to have_enqueued_job(SendWebPushNotificationJob).with(subscription.id, 'favourite', String, 'Food', Hash)
    end
  end

  describe '.vapid_keys_configured?' do
    it 'returns true when both keys are present' do
      result = described_class.send(:vapid_keys_configured?)

      expect(result).to be true
    end

    it 'returns false when public key is missing' do
      allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(nil)

      result = described_class.send(:vapid_keys_configured?)

      expect(result).to be false
    end

    it 'returns false when private key is missing' do
      allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return(nil)

      result = described_class.send(:vapid_keys_configured?)

      expect(result).to be false
    end
  end

  describe '.valid_webpush_keys?' do
    it 'returns false for blank keys' do
      blank_subscription = build(:web_push_subscription, p256dh_key: '', auth_key: '')
      expect(described_class.send(:valid_webpush_keys?, blank_subscription)).to be false
    end

    it 'returns false for invalid Base64' do
      invalid_subscription = build(:web_push_subscription,
                                   p256dh_key: 'invalid!@#',
                                   auth_key: 'invalid!@#')
      expect(described_class.send(:valid_webpush_keys?, invalid_subscription)).to be false
    end

    it 'returns false when encryption fails' do
      subscription = build(:web_push_subscription,
                           p256dh_key: Base64.strict_encode64('a' * 65),
                           auth_key: Base64.strict_encode64('b' * 16))
      allow(AesgcmEncryption).to receive(:encrypt).and_raise(ArgumentError, 'Invalid key')

      expect(described_class.send(:valid_webpush_keys?, subscription)).to be false
    end
  end

  describe 'sending to the push service' do
    let(:vapid_pem) { OpenSSL::PKey::EC.generate('prime256v1').to_pem }
    let(:client_key) { OpenSSL::PKey::EC.generate('prime256v1') }
    let(:subscription) do
      create(:web_push_subscription, :with_alerts, actor: actor,
                                                   p256dh_key: Base64.urlsafe_encode64(client_key.public_key.to_bn.to_s(2)),
                                                   auth_key: Base64.urlsafe_encode64(SecureRandom.random_bytes(16)))
    end

    def push_response(code, message = '')
      OutboundHttp::Response.new(code: code, message: message, body: '')
    end

    before do
      allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(Base64.encode64(vapid_pem))
      allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return(Base64.encode64(vapid_pem))
      allow(described_class).to receive(:ssrf_safe_url?).and_return(true)
    end

    def capture_push(code = 201)
      sent = {}
      allow(OutboundHttp).to receive(:request) do |method, url, **options|
        sent.merge!(method: method, url: url, **options)
        push_response(code)
      end
      sent
    end

    it 'tells the push service where to unsubscribe' do
      sent = capture_push

      described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')

      prefix = "#{Rails.application.config.activitypub.base_url}/api/web/push_subscriptions/"
      expect(sent).to include(method: :post, url: subscription.endpoint)
      expect(sent[:headers]['Unsubscribe-URL']).to start_with(prefix)
      token = CGI.unescape(sent[:headers]['Unsubscribe-URL'].delete_prefix(prefix))
      expect(WebPushSubscription.find_by_token_for(:unsubscribe, token)).to eq(subscription)
    end

    it 'waits for the push service only for a limited time and reads only the beginning of its answer' do
      sent = capture_push

      described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')

      expect(sent).to include(open_timeout: 10, read_timeout: 20, max_body_size: 4.kilobytes, truncate: true)
    end

    it 'names the origin of the push service, with a non-default port, as the audience' do
      subscription.update_columns(endpoint: 'https://push.example:8443/send/abc')
      sent = capture_push

      described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')

      token = sent[:headers]['Authorization'].delete_prefix('WebPush ')
      expect(JWT.decode(token, nil, false).first['aud']).to eq('https://push.example:8443')
    end

    it 'leaves the default port out of the audience' do
      subscription.update_columns(endpoint: 'https://push.example:443/send/abc')
      sent = capture_push

      described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')

      token = sent[:headers]['Authorization'].delete_prefix('WebPush ')
      expect(JWT.decode(token, nil, false).first['aud']).to eq('https://push.example')
    end

    it 'does not connect when the name of the push service resolves to an internal address at connection time' do
      allow(Resolv).to receive(:getaddresses).and_return(['10.0.0.5'])
      allow(Net::HTTP).to receive(:new)

      expect(described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')).to be false
      expect(Net::HTTP).not_to have_received(:new)
    end

    it 'removes the subscription when the push service rejects it' do
      allow(OutboundHttp).to receive(:request).and_return(push_response(404, 'Not Found'))

      described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')

      expect(WebPushSubscription.exists?(subscription.id)).to be false
      expect(Announcement.pluck(:content))
        .to contain_exactly(a_string_including('Push Client のプッシュ通知の購読を外しました。送り先(push.example)', 'HTTP 404'))
    end

    it 'keeps the subscription and reports a temporary failure when the push service is only busy' do
      allow(OutboundHttp).to receive(:request).and_return(push_response(429, 'Too Many Requests'))

      expect { described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body') }
        .to raise_error(WebPushDelivery::TemporaryFailure, /429/)
      expect(WebPushSubscription.exists?(subscription.id)).to be true
      expect(Announcement.count).to eq(0)
    end

    it 'removes a subscription whose keys cannot be used, without contacting the push service' do
      subscription.update_columns(p256dh_key: 'invalid!@#', auth_key: 'invalid!@#')
      allow(OutboundHttp).to receive(:request)

      expect(described_class.deliver_to_subscription(subscription, 'mention', 'Test', 'Body')).to be false

      expect(WebPushSubscription.exists?(subscription.id)).to be false
      expect(OutboundHttp).not_to have_received(:request)
      expect(Announcement.pluck(:content))
        .to contain_exactly(a_string_including('Push Client のプッシュ通知の購読を外しました。購読の暗号鍵が正しくなく'))
    end
  end

  describe '.send_push_notification with key validation' do
    let(:payload) { { title: 'Test', body: 'Test body' } }

    it 'handles OpenSSL::PKey::ECError gracefully when keys are valid' do
      allow(described_class).to receive(:valid_webpush_keys?).and_return(true)
      allow(described_class).to receive(:perform_webpush_send).and_raise(OpenSSL::PKey::ECError, 'EC_POINT_bn2point: invalid encoding')
      expect(Rails.logger).to receive(:error).with(/Encryption error/)

      result = described_class.send(:send_push_notification, subscription, payload)
      expect(result).to be false
    end
  end
end
