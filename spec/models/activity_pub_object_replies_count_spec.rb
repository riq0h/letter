# frozen_string_literal: true

require 'rails_helper'

# 返信先の返信数は、公開・未収載の返信が作られたら増やし、消えたら減らす
# (Mastodonの Status#increment_counter_caches / decrement_counter_caches と同じ)
RSpec.describe ActivityPubObject do
  let(:owner) { create(:actor, local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:parent) { create(:activity_pub_object, actor: owner, visibility: 'public') }

  def reply_to(target, actor: owner, visibility: 'public', **attributes)
    create(:activity_pub_object, actor: actor, visibility: visibility, in_reply_to_ap_id: target.ap_id, **attributes)
  end

  def replies_count
    parent.reload.replies_count
  end

  it 'counts the replies of the owner to the own post' do
    reply_to(parent)
    reply_to(parent, visibility: 'unlisted')

    expect(replies_count).to eq(2)
  end

  it 'counts a reply from another server however it was taken in' do
    reply_to(parent, actor: remote, local: false, ap_id: 'https://remote.example/notes/1')
    Search::RemoteResolverService.new.send(
      :create_remote_object,
      { 'id' => 'https://remote.example/notes/2', 'type' => 'Note', 'attributedTo' => remote.ap_id,
        'content' => '<p>Me too</p>', 'inReplyTo' => parent.ap_id, 'published' => Time.current.iso8601,
        'to' => ['https://www.w3.org/ns/activitystreams#Public'] }
    )

    expect(replies_count).to eq(2)
  end

  it 'counts a reply received from another server once' do
    reply = { 'id' => 'https://remote.example/notes/3', 'type' => 'Note', 'attributedTo' => remote.ap_id,
              'content' => '<p>Me too</p>', 'inReplyTo' => parent.ap_id, 'published' => Time.current.iso8601,
              'to' => ['https://www.w3.org/ns/activitystreams#Public'] }

    result = CreateActivityOrganizer.call({ 'type' => 'Create', 'actor' => remote.ap_id, 'object' => reply }, remote)

    expect(result).to be_success
    expect(replies_count).to eq(1)
  end

  it 'takes a deleted reply off the count' do
    kept = reply_to(parent)
    deleted = reply_to(parent, actor: remote, local: false, ap_id: 'https://remote.example/notes/4')
    expect(replies_count).to eq(2)

    deleted.destroy!

    expect(replies_count).to eq(1)
    expect(kept.reload.replies_count).to eq(0)
  end

  it 'does not count followers-only and direct replies, and does not take them off either' do
    reply_to(parent)
    hidden = [reply_to(parent, visibility: 'private'), reply_to(parent, visibility: 'direct')]
    expect(replies_count).to eq(1)

    hidden.each(&:destroy!)

    expect(replies_count).to eq(1)
  end

  it 'never lets the count go below zero' do
    reply = reply_to(parent)
    parent.update_column(:replies_count, 0)

    reply.destroy!

    expect(replies_count).to eq(0)
  end

  it 'leaves posts that are not replies alone' do
    create(:activity_pub_object, actor: owner)

    expect(replies_count).to eq(0)
  end
end
