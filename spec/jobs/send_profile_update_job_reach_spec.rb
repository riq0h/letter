# frozen_string_literal: true

require 'rails_helper'

# プロフィールの更新(Update)は、フォロワーのサーバだけでなく、こちらを最近知ったサーバにも届ける
# (MastodonのActivityPub::UpdateDistributionWorkerがAccountReachFinderで決めるのと同じ)
RSpec.describe SendProfileUpdateJob do
  let(:me) { create(:actor) }
  let(:sender) { instance_double(ActivitySender) }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })
  end

  it 'sends the Update to an account followed recently, which does not follow back' do
    followed = create(:actor, :remote, domain: 'followed.example', ap_id: 'https://followed.example/users/star',
                                       inbox_url: 'https://followed.example/users/star/inbox')
    create(:follow, actor: me, target_actor: followed, accepted: true)

    described_class.perform_now(me.id)

    expect(sender).to have_received(:send_activity)
      .with(hash_including(target_inbox: 'https://followed.example/users/star/inbox', signing_actor: me,
                           activity: hash_including('type' => 'Update', 'actor' => me.ap_id)))
  end
end
