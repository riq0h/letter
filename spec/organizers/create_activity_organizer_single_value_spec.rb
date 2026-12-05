# frozen_string_literal: true

require 'rails_helper'

# 要素が1つだけのプロパティ(to・tag・attachment・inReplyTo)を配列にしないサーバの投稿も取り込む
# (Mastodonの as_array・value_or_id と同じ受け取り方)
RSpec.describe CreateActivityOrganizer do
  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:owner) { create(:actor, username: 'owner', local: true) }

  def call(object)
    base = { 'id' => 'https://remote.example/notes/1', 'type' => 'Note', 'attributedTo' => sender.ap_id,
             'published' => Time.current.iso8601 }
    described_class.call({ 'type' => 'Create', 'actor' => sender.ap_id, 'object' => base.merge(object) }, sender)
  end

  it 'takes in a direct message whose single recipient is not in an array' do
    result = call('content' => '<p>Hello</p>', 'to' => owner.ap_id,
                  'tag' => { 'type' => 'Mention', 'href' => owner.ap_id })

    expect(result).to be_success
    expect(result.object.visibility).to eq('direct')
    expect(result.object.reload.conversation).to be_present
    expect(result.object.conversation.participants).to include(owner, sender)
  end

  it 'takes in a single attachment that is not in an array' do
    create(:follow, :accepted, actor: owner, target_actor: sender)
    result = call('content' => '', 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                  'attachment' => { 'type' => 'Document', 'mediaType' => 'image/png',
                                    'url' => 'https://files.remote.example/picture.png' })

    expect(result).to be_success
    expect(result.object.media_attachments.pluck(:remote_url)).to eq(['https://files.remote.example/picture.png'])
  end

  it 'counts a vote whose inReplyTo is an object' do
    question = create(:activity_pub_object, actor: owner, object_type: 'Question', ap_id: 'https://letter.test/posts/poll1')
    create(:poll, object: question)

    expect { call('name' => 'Option 1', 'inReplyTo' => { 'id' => question.ap_id, 'type' => 'Question' }) }
      .to change(PollVote, :count).by(1)
    expect(ActivityPubObject.where(ap_id: 'https://remote.example/notes/1')).not_to exist
  end
end
