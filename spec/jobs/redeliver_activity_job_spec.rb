# frozen_string_literal: true

require 'rails_helper'

# 配送に失敗した宛先へ、Mastodonの2倍の間隔で送り直す
RSpec.describe RedeliverActivityJob do
  include ActiveSupport::Testing::TimeHelpers

  let(:actor) { create(:actor, local: true) }
  let(:inbox) { 'https://down.example/inbox' }
  let(:announce) { create(:activity, actor: actor, activity_type: 'Announce', object_ap_id: nil) }
  let(:payload) { { 'id' => announce.ap_id, 'type' => 'Announce', 'actor' => actor.ap_id } }
  let(:sender) { instance_double(ActivitySender) }

  before { allow(ActivitySender).to receive(:new).and_return(sender) }

  def remote_answers(result)
    allow(sender).to receive(:send_activity).and_return(result)
  end

  describe '.retry_delay' do
    it 'waits twice as long as Mastodon before each retry' do
      expect(described_class.retry_delay(0)).to eq(30.seconds)
      expect(described_class.retry_delay(15)).to be_between(2 * ((15**4) + 15), (3 * (15**4)) + 30)
    end

    # Mastodonは16回送り直し、最後まで失敗すると2〜3日で諦める
    it 'keeps retrying for about 4 to 6 days in all' do
      total = (0...described_class::MAX_RETRIES).sum { |count| described_class.retry_delay(count) }

      expect(total).to be_between(4.days, 6.2.days)
    end
  end

  it 'delivers the activity again and clears the failure record of the server' do
    create(:unavailable_server, domain: 'down.example', first_error_at: 1.hour.ago, last_error_at: 1.hour.ago)
    remote_answers({ success: true, code: 202 })

    expect { described_class.perform_now(payload, inbox, actor.id, 1) }.not_to have_enqueued_job
    expect(sender).to have_received(:send_activity).with(activity: payload, target_inbox: inbox, signing_actor: actor)
    expect(UnavailableServer.exists?(domain: 'down.example')).to be false
  end

  it 'schedules the next retry with a longer wait while the server is temporarily down' do
    remote_answers({ success: false, code: 503, error: '503 - unavailable' })

    freeze_time do
      allow(described_class).to receive(:retry_delay).and_call_original
      expect { described_class.perform_now(payload, inbox, actor.id, 3) }
        .to have_enqueued_job(described_class).with(payload, inbox, actor.id, 4)
      expect(described_class).to have_received(:retry_delay).with(3)
    end
    expect(UnavailableServer.find_by(domain: 'down.example')).to have_attributes(error_count: 1)
  end

  it 'gives up after the last retry' do
    remote_answers({ success: false, error: 'Timeout: execution expired' })

    expect { described_class.perform_now(payload, inbox, actor.id, described_class::MAX_RETRIES) }
      .not_to have_enqueued_job
  end

  # 相手が受け取らないと答えた応答は、成功とも失敗とも数えない(Mastodonの unsalvageable と同じ)
  [410, 404, 501].each do |code|
    it "neither retries nor touches the failure record of the server when it answers #{code}" do
      create(:unavailable_server, domain: 'down.example', failure_days: 3, error_count: 5)
      remote_answers({ success: false, code: code, error: "#{code} - not taken" })

      expect { described_class.perform_now(payload, inbox, actor.id, 1) }.not_to have_enqueued_job
      expect(UnavailableServer.find_by(domain: 'down.example')).to have_attributes(failure_days: 3, error_count: 5)
    end
  end

  it 'does not deliver to a server whose failures have lasted for the failure period' do
    create(:unavailable_server, :stopped, domain: 'down.example')
    allow(sender).to receive(:send_activity)

    expect { described_class.perform_now(payload, inbox, actor.id, 1) }.not_to have_enqueued_job
    expect(sender).not_to have_received(:send_activity)
  end

  # 投稿を消した・ブーストを取り消したあとで、古い操作を届けない
  it 'does not deliver an activity that has been withdrawn since' do
    announce.destroy!
    allow(sender).to receive(:send_activity)

    described_class.perform_now(payload, inbox, actor.id, 1)

    expect(sender).not_to have_received(:send_activity)
  end

  it 'delivers activities that cannot be withdrawn without looking them up' do
    remote_answers({ success: true, code: 202 })
    add = { 'id' => "#{actor.ap_id}#add/1", 'type' => 'Add', 'actor' => actor.ap_id }

    described_class.perform_now(add, inbox, actor.id, 1)

    expect(sender).to have_received(:send_activity).with(hash_including(activity: add))
  end
end
