# frozen_string_literal: true

require 'rails_helper'

# ピン留めした・外したことは、Add・Removeで、アカウントのピン留めのコレクションを対象にして知らせる
RSpec.describe 'Jobs announcing pinned statuses' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:note) { create(:activity_pub_object, :note, actor: owner) }
  let(:sent) { [] }

  before do
    follower = create(:actor, :remote)
    create(:follow, actor: follower, target_actor: owner, accepted: true)
    sender = instance_double(ActivitySender)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) do |activity:, **|
      sent << activity
      { success: true, code: 202 }
    end
  end

  it 'sends an Add targeting the featured collection of the account' do
    SendPinnedStatusAddJob.perform_now(owner.id, note.id)

    expect(sent.size).to eq(1)
    expect(sent.first).to include('type' => 'Add', 'actor' => owner.ap_id, 'object' => note.ap_id,
                                  'target' => owner.featured_url)
    expect(sent.first['id']).to start_with("#{owner.ap_id}#add-#{note.id}-")
  end

  it 'sends a Remove targeting the featured collection of the account' do
    SendPinnedStatusRemoveJob.perform_now(owner.id, note.id)

    expect(sent.first).to include('type' => 'Remove', 'object' => note.ap_id, 'target' => owner.featured_url)
    expect(sent.first['id']).to start_with("#{owner.ap_id}#remove-#{note.id}-")
  end
end
