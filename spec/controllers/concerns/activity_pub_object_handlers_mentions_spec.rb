# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿の編集を受けたら、メンションも編集後の tag に合わせる(Mastodonの update_mentions! と同じ)。
# 外れた他サーバのアカウントへのメンションは消し、こちらのユーザへのメンションは残す
RSpec.describe ActivityPubObjectHandlers do
  include ActiveJob::TestHelper

  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:bob) { create(:actor, :remote, username: 'bob', domain: 'other.example', ap_id: 'https://other.example/users/bob') }
  let(:dave) { create(:actor, :remote, username: 'dave', domain: 'other.example', ap_id: 'https://other.example/users/dave') }
  let(:unknown_uri) { 'https://far.example/users/carol' }
  let(:status) { create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/1') }
  let(:handler) do
    Class.new do
      include ActivityPubObjectHandlers

      def initialize(sender) = @sender = sender
      def run(object_data) = update_object_content(object_data)
    end.new(author)
  end

  def edit(hrefs)
    handler.run('id' => status.ap_id, 'type' => 'Note', 'content' => '<p>Edited</p>', 'updated' => Time.current.iso8601,
                'tag' => hrefs.map { |href| { 'type' => 'Mention', 'href' => href } })
  end

  def record_mention(actor)
    Mention.create!(object: status, actor: actor, ap_id: "#{status.ap_id}#mention-#{actor.id}")
  end

  it 'adds the accounts the edit mentions and drops the remote ones it no longer mentions' do
    record_mention(owner)
    record_mention(dave)

    edit([bob.ap_id, unknown_uri])

    expect(status.mentioned_actors.reload).to contain_exactly(owner, bob)
    expect(ResolveMentionJob).to have_been_enqueued.with(status.id, unknown_uri)
  end

  it 'notifies the user of this server when an edit newly mentions them' do
    edit([owner.ap_id])

    expect(Notification.where(account: owner, notification_type: 'mention')).to exist
  end
end
