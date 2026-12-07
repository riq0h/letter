# frozen_string_literal: true

require 'rails_helper'

# 自分の投稿のCreate・Update・Deleteを届ける宛先(MastodonのStatusReachFinderと同じ)
RSpec.describe StatusReachFinder do
  include ActiveJob::TestHelper

  let(:author) { create(:actor, local: true) }
  let(:follower) { remote_actor('mio', 'followers.example', shared_inbox: 'https://followers.example/inbox') }
  let(:stranger) { remote_actor('ren', 'strangers.example') }
  let!(:relay) { create(:relay, :accepted) }

  before { create(:follow, :accepted, actor: follower, target_actor: author) }

  def remote_actor(name, domain, shared_inbox: nil)
    create(:actor, :remote, username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                            inbox_url: "https://#{domain}/users/#{name}/inbox", shared_inbox_url: shared_inbox)
  end

  def remote_post(actor, attributes = {})
    create(:activity_pub_object, :remote, { actor: actor, ap_id: "https://#{actor.domain}/notes/#{SecureRandom.hex(4)}" }.merge(attributes))
  end

  def own_post(attributes = {})
    create(:activity_pub_object, { actor: author, content: 'Hello' }.merge(attributes))
  end

  def inboxes(status, unsafe: false)
    described_class.new(status, unsafe: unsafe).inboxes
  end

  def enqueued_inboxes(activity)
    enqueued_jobs.select { |job| job[:job] == SendActivityJob && job[:args].first == activity.id }
                 .flat_map { |job| job[:args].last }
  end

  it 'reaches the author of the replied-to post even when the reply does not mention them' do
    parent = remote_post(stranger)

    expect(inboxes(own_post(in_reply_to_ap_id: parent.ap_id)))
      .to contain_exactly('https://followers.example/inbox', stranger.inbox_url, relay.inbox_url)
  end

  it 'sends a public post to a relay set to send only as well' do
    relay.update!(direction: 'broadcast')

    expect(inboxes(own_post)).to contain_exactly('https://followers.example/inbox', relay.inbox_url)
  end

  it 'does not reach the author of the replied-to post for a followers-only or direct reply' do
    parent = remote_post(stranger)

    expect(inboxes(own_post(in_reply_to_ap_id: parent.ap_id, visibility: 'private')))
      .to contain_exactly('https://followers.example/inbox')
    expect(inboxes(own_post(in_reply_to_ap_id: parent.ap_id, visibility: 'direct'))).to be_empty
  end

  it 'reaches the author of the quoted post' do
    status = own_post(visibility: 'unlisted')
    QuotePost.record!(status, remote_post(stranger))

    expect(inboxes(status)).to contain_exactly('https://followers.example/inbox', stranger.inbox_url)
  end

  it 'reaches the accounts that boosted, favourited, quoted or replied to a public post' do
    booster = remote_actor('aoi', 'boost.example', shared_inbox: 'https://boost.example/inbox')
    fan = remote_actor('sora', 'fav.example')
    quoter = remote_actor('yui', 'quote.example')
    replier = remote_actor('kai', 'reply.example')
    status = own_post
    create(:reblog, actor: booster, object: status)
    create(:favourite, actor: fan, object: status)
    QuotePost.record!(remote_post(quoter), status)
    remote_post(replier, in_reply_to_ap_id: status.ap_id)

    expect(inboxes(status)).to contain_exactly(
      'https://followers.example/inbox', relay.inbox_url, 'https://boost.example/inbox',
      fan.inbox_url, quoter.inbox_url, replier.inbox_url
    )
  end

  it 'reaches those who interacted with a followers-only post only for its deletion' do
    status = own_post(visibility: 'private')
    create(:favourite, actor: stranger, object: status)

    expect(inboxes(status)).to contain_exactly('https://followers.example/inbox')
    expect(inboxes(status, unsafe: true)).to contain_exactly('https://followers.example/inbox', stranger.inbox_url)
  end

  it 'uses the shared inbox of a mentioned account and sends once per inbox' do
    neighbour = remote_actor('nagi', 'followers.example', shared_inbox: 'https://followers.example/inbox')
    status = own_post(visibility: 'unlisted')
    Mention.create!(object: status, actor: neighbour)

    expect(inboxes(status)).to eq(['https://followers.example/inbox'])
  end

  it 'leaves out suspended accounts, except for a deletion' do
    follower.update!(suspended: true)
    status = own_post(visibility: 'unlisted')

    expect(inboxes(status)).to be_empty
    expect(inboxes(status, unsafe: true)).to eq(['https://followers.example/inbox'])
  end

  it 'reaches the accounts that an edit stopped mentioning, only for a public or unlisted post' do
    unlisted = own_post(visibility: 'unlisted')
    followers_only = own_post(visibility: 'private')

    expect(described_class.new(unlisted, unmentioned_actor_ids: [stranger.id]).inboxes)
      .to contain_exactly('https://followers.example/inbox', stranger.inbox_url)
    expect(described_class.new(followers_only, unmentioned_actor_ids: [stranger.id]).inboxes)
      .to contain_exactly('https://followers.example/inbox')
  end

  it 'reaches the accounts that an earlier version of the post mentioned, only for its deletion' do
    status = own_post(visibility: 'direct', content: '<p>Hi</p>')
    create(:status_edit, object: status,
                         content: %(<p><a href="#{stranger.ap_id}" class="h-card u-url mention"><span class="p-nickname">@ren</span></a> Hi</p>))

    expect(inboxes(status)).to be_empty
    expect(inboxes(status, unsafe: true)).to eq([stranger.inbox_url])
  end

  it 'gives the reach to the edit and the creation of the post' do
    parent = remote_post(stranger)
    booster = remote_actor('aoi', 'boost.example')
    status = own_post(in_reply_to_ap_id: parent.ap_id, visibility: 'unlisted')
    create(:reblog, actor: booster, object: status)

    expect(status.send(:distribution_inboxes))
      .to contain_exactly('https://followers.example/inbox', stranger.inbox_url, booster.inbox_url)
  end

  it 'delivers the deletion of a direct post to the account that favourited it' do
    status = own_post(visibility: 'direct')
    create(:favourite, actor: stranger, object: status)

    status.destroy!

    delete = Activity.find_by!(activity_type: 'Delete', target_ap_id: status.ap_id)
    expect(enqueued_inboxes(delete)).to eq([stranger.inbox_url])
  end
end
