# frozen_string_literal: true

require 'rails_helper'

# プロフィールの更新・ピン留め・フォローの拒否の配送も、投稿の配送(SendActivityJob)と同じく、
# 配送を止めているサーバには送らず、成否をサーバごとに記録する
RSpec.describe 'Delivery to servers that keep failing', type: :job do
  let(:me) { create(:actor) }
  let(:sender) { instance_double(ActivitySender) }

  def follower_on(domain)
    create(:actor, :remote, domain: domain, ap_id: "https://#{domain}/users/fan",
                            inbox_url: "https://#{domain}/users/fan/inbox").tap do |follower|
      create(:follow, actor: follower, target_actor: me, accepted: true)
    end
  end

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })
  end

  describe 'a profile update' do
    it 'skips a server whose failures have lasted for the failure period' do
      follower_on('down.example')
      follower_on('up.example')
      create(:unavailable_server, :stopped, domain: 'down.example')

      SendProfileUpdateJob.perform_now(me.id)

      expect(sender).not_to have_received(:send_activity).with(hash_including(target_inbox: 'https://down.example/users/fan/inbox'))
      expect(sender).to have_received(:send_activity).with(hash_including(target_inbox: 'https://up.example/users/fan/inbox'))
    end

    it 'records a server that does not respond and clears a server that answers again' do
      follower_on('slow.example')
      follower_on('back.example')
      create(:unavailable_server, domain: 'back.example', first_error_at: 2.days.ago, last_error_at: 1.hour.ago)
      allow(sender).to receive(:send_activity).with(hash_including(target_inbox: 'https://slow.example/users/fan/inbox'))
                                              .and_return({ success: false, error: 'Timeout: execution expired' })

      SendProfileUpdateJob.perform_now(me.id)

      expect(UnavailableServer.find_by(domain: 'slow.example')).to have_attributes(error_count: 1, reason: 'timeout')
      expect(UnavailableServer.exists?(domain: 'back.example')).to be(false)
    end

    # 相手が受け取らないと答えた応答(401・408・429を除く4xxと501)は、成功とも失敗とも数えない(Mastodonと同じ)。
    # 落ちかけのサーバや、どのURLにも404を返すドメインの失敗した日の数を消さない
    [404, 501].each do |code|
      it "leaves the failure record of a server that answers #{code}" do
        follower_on('parked.example')
        create(:unavailable_server, domain: 'parked.example', failure_days: 3, error_count: 5)
        allow(sender).to receive(:send_activity).and_return({ success: false, code: code, error: "#{code} - refused" })

        expect { SendProfileUpdateJob.perform_now(me.id) }.not_to have_enqueued_job(RedeliverActivityJob)

        expect(UnavailableServer.find_by(domain: 'parked.example')).to have_attributes(failure_days: 3, error_count: 5)
      end
    end
  end

  it 'does not send a Reject to a server whose failures have lasted for the failure period' do
    follower = create(:actor, :remote, domain: 'down.example', ap_id: 'https://down.example/users/fan',
                                       inbox_url: 'https://down.example/users/fan/inbox')
    create(:unavailable_server, :stopped, domain: 'down.example')

    SendRejectFollowJob.perform_now(me.id, follower.id, 'https://down.example/follows/1')

    expect(sender).not_to have_received(:send_activity)
  end
end
