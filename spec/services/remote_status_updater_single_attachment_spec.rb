# frozen_string_literal: true

require 'rails_helper'

# 編集された投稿の添付が1つだけで配列でないときも、その添付を取り込む
RSpec.describe RemoteStatusUpdater do
  let(:remote) { create(:actor, :remote) }
  let(:post) { create(:activity_pub_object, :remote, actor: remote, content: '<p>first</p>', published_at: 3.hours.ago) }

  def edit(extra)
    { 'id' => post.ap_id, 'type' => 'Note', 'content' => '<p>first</p>', 'updated' => 1.hour.ago.iso8601 }.merge(extra)
  end

  it 'replaces the attachments with the single one' do
    create(:media_attachment, actor: remote, object: post, remote_url: 'https://files.remote.example/old.png')
    attachment = { 'type' => 'Document', 'mediaType' => 'image/png', 'url' => 'https://files.remote.example/new.png' }

    expect(described_class.new(post, edit('attachment' => attachment)).apply_edit!).to be true

    expect(post.reload.ordered_media_attachments.map(&:remote_url)).to eq(['https://files.remote.example/new.png'])
  end

  it 'keeps the attachment when the single one is the one the post already has' do
    media = create(:media_attachment, actor: remote, object: post, remote_url: 'https://files.remote.example/old.png')
    attachment = { 'type' => 'Document', 'mediaType' => 'image/png', 'url' => media.remote_url, 'name' => media.description }

    expect { described_class.new(post, edit('attachment' => attachment)).apply_edit! }
      .not_to(change { post.reload.media_attachments.count })
    expect(post.edited_at).to be_nil
  end
end
