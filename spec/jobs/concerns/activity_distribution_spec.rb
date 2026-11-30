# frozen_string_literal: true

require 'rails_helper'

# フォロワーへ配る活動(ピン留め・プロフィール更新など)も、一時的な不調で届かなければ送り直す
RSpec.describe ActivityDistribution do
  let(:distributor) do
    Class.new do
      include ActivityDistribution

      public :distribute_activity
    end.new
  end
  let(:actor) { create(:actor, local: true) }
  let(:sender) { instance_double(ActivitySender) }
  let(:activity) { { 'id' => "#{actor.ap_id}#add/1", 'type' => 'Add', 'actor' => actor.ap_id } }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    [%w[up up.example], %w[down down.example]].each do |name, domain|
      follower = create(:actor, :remote, username: name, domain: domain,
                                         ap_id: "https://#{domain}/users/#{name}", inbox_url: "https://#{domain}/users/#{name}/inbox")
      create(:follow, :accepted, actor: follower, target_actor: actor)
    end
    allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })
    allow(sender).to receive(:send_activity).with(hash_including(target_inbox: 'https://down.example/users/down/inbox'))
                                            .and_return({ success: false, code: 503, error: '503 - unavailable' })
  end

  it 'schedules redelivery only to the follower whose server was temporarily down' do
    expect { distributor.distribute_activity(activity, actor) }
      .to have_enqueued_job(RedeliverActivityJob).exactly(:once)
      .and have_enqueued_job(RedeliverActivityJob).with(activity, 'https://down.example/users/down/inbox', actor.id, 1)
  end
end
