# frozen_string_literal: true

require 'rails_helper'

# ブロックした相手・通知もミュートした相手が含まれる投稿(その相手もメンションされている、その相手への返信)では、
# 第三者からのメンションの通知を作らない(Mastodonの NotifyService の blocked_mention? と同じ)
RSpec.describe 'Mentions in posts that involve a blocked or muted account', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) { create(:actor, :remote, username: 'author') }
  let(:unwanted) { create(:actor, :remote, username: 'unwanted') }
  let(:bystander) { create(:actor, :remote, username: 'bystander') }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{author.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
  end

  # author の投稿を受け取る。メンションは文書の順に、所有者を先頭にして並べる
  def receive_post(mentioning: [], in_reply_to: nil)
    note = { 'id' => "#{author.ap_id}/statuses/#{SecureRandom.hex(4)}", 'type' => 'Note', 'attributedTo' => author.ap_id,
             'content' => '<p>hello</p>', 'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'cc' => [owner.ap_id],
             'published' => Time.current.iso8601, 'inReplyTo' => in_reply_to&.ap_id,
             'tag' => [owner, *mentioning].map { |actor| { 'type' => 'Mention', 'href' => actor.ap_id } } }.compact
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{note['id']}/activity", 'type' => 'Create',
                 'actor' => author.ap_id, 'object' => note }
    perform_enqueued_jobs { post '/inbox', params: activity.to_json, headers: headers }
    expect(response).to have_http_status(:accepted)
    ActivityPubObject.find_by!(ap_id: note['id'])
  end

  def mention_notifications
    Notification.where(account: owner, notification_type: 'mention')
  end

  it 'does not notify about a post that also mentions a blocked account' do
    create(:block, actor: owner, target_actor: unwanted)

    status = receive_post(mentioning: [bystander, unwanted])

    expect(status.mentions.order(:id).map(&:actor)).to eq([owner, bystander, unwanted])
    expect(mention_notifications).to be_empty
  end

  it 'does not notify about a reply to a post by a blocked account' do
    create(:block, actor: owner, target_actor: unwanted)
    parent = create(:activity_pub_object, :remote, actor: unwanted)

    receive_post(in_reply_to: parent)

    expect(mention_notifications).to be_empty
  end

  it 'does not notify about a post that also mentions an account muted together with its notifications' do
    create(:mute, actor: owner, target_actor: unwanted, notifications: true)

    receive_post(mentioning: [unwanted])

    expect(mention_notifications).to be_empty
  end

  it 'still notifies when the other account is muted without its notifications' do
    create(:mute, actor: owner, target_actor: unwanted, notifications: false)

    receive_post(mentioning: [unwanted])

    expect(mention_notifications.count).to eq(1)
  end

  it 'still notifies about a post that mentions accounts the owner has nothing against' do
    create(:block, actor: owner, target_actor: unwanted)
    parent = create(:activity_pub_object, :remote, actor: bystander)

    status = receive_post(mentioning: [bystander], in_reply_to: parent)

    expect(mention_notifications.pluck(:activity_id)).to eq([status.id.to_s])
  end
end
