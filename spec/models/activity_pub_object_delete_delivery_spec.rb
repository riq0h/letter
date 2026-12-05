# frozen_string_literal: true

require 'rails_helper'

# 投稿の削除(Delete)は、投稿を届けた相手(メンション先、DM以外ならフォロワー、公開ならリレー)に届ける。
# 届かなければ、消したはずの投稿が相手のサーバに残る
RSpec.describe ActivityPubObject do
  include ActiveJob::TestHelper

  let(:author) { create(:actor, local: true) }
  let(:follower) do
    create(:actor, :remote, domain: 'followers.example', inbox_url: 'https://followers.example/users/mio/inbox',
                            shared_inbox_url: 'https://followers.example/inbox')
  end
  let(:mentioned) do
    create(:actor, :remote, domain: 'mentioned.example', inbox_url: 'https://mentioned.example/users/ren/inbox')
  end
  let!(:relay) { create(:relay, :accepted) }

  before do
    create(:follow, :accepted, actor: follower, target_actor: author)
    create(:relay, :pending)
  end

  def create_status(visibility, mention: true)
    status = create(:activity_pub_object, actor: author, visibility: visibility)
    Mention.create!(object: status, actor: mentioned) if mention
    status
  end

  # 投稿を消したときに作られるDeleteと、その配送に積まれた宛先
  def delete_delivery(status)
    status.destroy!
    activity = Activity.find_by!(activity_type: 'Delete', target_ap_id: status.ap_id)
    jobs = enqueued_jobs.select { |job| job[:job] == SendActivityJob && job[:args].first == activity.id }
    [activity, jobs.flat_map { |job| job[:args].last }]
  end

  def delete_inboxes(status)
    delete_delivery(status).last
  end

  it 'sends the deletion of a followers-only post to the followers and the mentioned accounts' do
    expect(delete_inboxes(create_status('private')))
      .to contain_exactly('https://followers.example/inbox', mentioned.inbox_url)
  end

  it 'sends the deletion of a direct post to the mentioned accounts only' do
    expect(delete_inboxes(create_status('direct'))).to eq([mentioned.inbox_url])
  end

  it 'sends the deletion of an unlisted post to the followers and the mentioned accounts, not to the relays' do
    expect(delete_inboxes(create_status('unlisted')))
      .to contain_exactly('https://followers.example/inbox', mentioned.inbox_url)
  end

  it 'sends the deletion of a public post to the followers, the mentioned accounts and the subscribed relays' do
    expect(delete_inboxes(create_status('public')))
      .to contain_exactly('https://followers.example/inbox', mentioned.inbox_url, relay.inbox_url)
  end

  it 'sends the deletion to the same inboxes as the creation' do
    %w[public unlisted private direct].each do |visibility|
      status = create_status(visibility)
      created_for = status.send(:distribution_inboxes)

      expect(delete_inboxes(status)).to match_array(created_for)
    end
  end

  # アカウントごと消すときは、投稿ごとの削除は送らない。アカウントの削除を1回だけ送る(Mastodonと同じ)
  it 'does not send the deletion of each post when the account is deleted with its posts' do
    status = create_status('public')

    expect { author.destroy! }.not_to have_enqueued_job(SendActivityJob)
    expect(described_class.exists?(status.id)).to be false
    expect(Activity.where(activity_type: 'Delete')).to be_empty
  end

  it 'does not deliver anything when a remote post is removed' do
    status = create(:activity_pub_object, :remote, actor: mentioned)

    expect { status.destroy! }.not_to have_enqueued_job(SendActivityJob)
    expect(Activity.where(activity_type: 'Delete')).to be_empty
  end

  it 'addresses the Delete to Public and carries a Tombstone, whatever the visibility' do
    %w[public private direct].each do |visibility|
      status = create_status(visibility)
      activity, = delete_delivery(status)

      data = SendActivityJob.new.send(:build_activity_data, activity)

      expect(data).to include(
        'id' => activity.ap_id,
        'type' => 'Delete',
        'actor' => author.ap_id,
        'to' => ['https://www.w3.org/ns/activitystreams#Public'],
        'object' => { 'id' => status.ap_id, 'type' => 'Tombstone', 'atomUri' => status.ap_id }
      )
      expect(ActivitiesController.new.send(:build_activity_data, activity)).to include(data.slice('to', 'object'))
    end
  end
end
