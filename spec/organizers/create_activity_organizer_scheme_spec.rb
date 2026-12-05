# frozen_string_literal: true

require 'rails_helper'

# 受け取った投稿の id・url・添付のURLは http(s) のものだけを使う(Mastodonと同じ)
RSpec.describe CreateActivityOrganizer do
  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }

  before { create(:follow, :accepted, actor: create(:actor, local: true), target_actor: sender) }

  def create_note(object)
    note = { 'type' => 'Note', 'content' => '<p>hello</p>', 'attributedTo' => sender.ap_id }.merge(object)
    described_class.call({ 'type' => 'Create', 'object' => note }, sender)
  end

  it 'does not store a post whose id is not http(s), even on the sender host' do
    create_note('id' => 'javascript://remote.example/%0Aalert(1)')

    expect(ActivityPubObject.where(actor: sender)).to be_empty
  end

  it 'keeps only an http(s) url of the post, taking href from a Link object' do
    create_note('id' => 'https://remote.example/notes/1',
                'url' => { 'type' => 'Link', 'href' => 'https://remote.example/@alice/1' })
    create_note('id' => 'https://remote.example/notes/2', 'url' => 'javascript:alert(1)')

    expect(ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/1').url).to eq('https://remote.example/@alice/1')
    expect(ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/2').url).to be_nil
  end

  it 'skips an attachment whose URL is not http(s) and takes href from a Link object' do
    create_note('id' => 'https://remote.example/notes/3',
                'attachment' => [
                  { 'type' => 'Document', 'mediaType' => 'image/png', 'url' => 'javascript://remote.example/%0Aalert(1)' },
                  { 'type' => 'Document', 'mediaType' => 'image/png',
                    'url' => { 'type' => 'Link', 'href' => 'https://files.remote.example/a.png' } }
                ])

    post = ActivityPubObject.find_by(ap_id: 'https://remote.example/notes/3')
    expect(post.media_attachments.pluck(:remote_url)).to eq(['https://files.remote.example/a.png'])
  end
end
