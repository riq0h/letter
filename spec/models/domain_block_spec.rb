# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DomainBlock do
  include ActiveJob::TestHelper

  let(:user) { create(:actor) }
  let(:follower) { create(:actor, :remote, domain: 'blocked.example', ap_id: 'https://blocked.example/users/kai') }

  it 'ends the follow from the blocked domain and tells that server' do
    follow = create(:follow, :accepted, actor: follower, target_actor: user)

    expect do
      perform_enqueued_jobs(except: SendRejectFollowJob) { user.domain_blocks.create!(domain: 'blocked.example') }
    end.to have_enqueued_job(SendRejectFollowJob).with(user.id, follower.id, follow.follow_activity_ap_id)

    expect(Follow.exists?(follow.id)).to be(false)
  end
end
