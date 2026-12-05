# frozen_string_literal: true

require 'rails_helper'

# ドメインブロックしたら、そのドメインのアカウントとのフォロー関係を外し、相手のサーバにも伝える
RSpec.describe AfterDomainBlockJob do
  include ActiveJob::TestHelper

  let(:user) { create(:actor) }
  let(:blocked_follower) { create(:actor, :remote, domain: 'blocked.example', ap_id: 'https://blocked.example/users/kai') }
  let(:blocked_requester) { create(:actor, :remote, domain: 'blocked.example', ap_id: 'https://blocked.example/users/mio') }
  let(:blocked_followee) { create(:actor, :remote, domain: 'Blocked.example', ap_id: 'https://blocked.example/users/sora') }
  let(:blocked_pending) { create(:actor, :remote, domain: 'blocked.example', ap_id: 'https://blocked.example/users/yui') }

  let!(:follower_follow) { create(:follow, :accepted, actor: blocked_follower, target_actor: user) }
  let!(:request_follow) { create(:follow, actor: blocked_requester, target_actor: user, accepted: false) }
  let!(:followee_follow) { create(:follow, :accepted, actor: user, target_actor: blocked_followee) }
  let!(:pending_follow) { create(:follow, actor: user, target_actor: blocked_pending, accepted: false) }
  let!(:other_follows) do
    other = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/ren')
    [create(:follow, :accepted, actor: other, target_actor: user),
     create(:follow, :accepted, actor: user, target_actor: other)]
  end

  def block_domain
    perform_enqueued_jobs(only: described_class) do
      user.domain_blocks.create!(domain: 'blocked.example')
    end
  end

  it 'runs after the domain block is saved' do
    expect { user.domain_blocks.create!(domain: 'blocked.example') }
      .to have_enqueued_job(described_class).with(user.id, 'blocked.example')
  end

  it 'still ends the follows when the block was lifted before the job ran' do
    described_class.perform_now(user.id, 'blocked.example')

    expect(Follow.exists?(follower_follow.id)).to be(false)
    expect(Follow.exists?(followee_follow.id)).to be(false)
  end

  it 'removes followers on the domain and tells their server with a Reject' do
    expect { block_domain }.to have_enqueued_job(SendRejectFollowJob)
      .with(user.id, blocked_follower.id, follower_follow.follow_activity_ap_id)

    expect(Follow.exists?(follower_follow.id)).to be(false)
  end

  it 'rejects pending follow requests from the domain' do
    expect { block_domain }.to have_enqueued_job(SendRejectFollowJob)
      .with(user.id, blocked_requester.id, request_follow.follow_activity_ap_id)

    expect(Follow.exists?(request_follow.id)).to be(false)
  end

  it 'unfollows accounts on the domain and sends an Undo' do
    block_domain

    expect(Follow.exists?(followee_follow.id)).to be(false)
    expect(Activity.where(activity_type: 'Undo', actor: user, target_ap_id: followee_follow.follow_activity_ap_id)).to exist
  end

  it 'keeps the own pending follow requests to the domain and every follow with other domains' do
    block_domain

    expect(Follow.exists?(pending_follow.id)).to be(true)
    expect(Follow.where(id: other_follows.map(&:id)).count).to eq(2)
  end
end
