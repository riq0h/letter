# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿が編集されて添付が作り直されたときも、新しく受け取った投稿と同じく取り込む
RSpec.describe ActivityPubObjectHandlers do
  include ActiveJob::TestHelper

  let(:handler) do
    Class.new do
      include ActivityPubObjectHandlers

      public :update_object_attachments
    end.new
  end
  let(:remote) { create(:actor, :remote) }
  let(:post) { create(:activity_pub_object, :remote, actor: remote) }

  it 'queues the download of the new attachments' do
    attachments = [{ 'type' => 'Document', 'mediaType' => 'video/mp4', 'url' => 'https://files.remote.example/clip.mp4' }]

    expect { handler.update_object_attachments(post, { 'attachment' => attachments }) }
      .to have_enqueued_job(RemoteMediaDownloadJob)
    expect(post.reload.media_attachments.size).to eq(1)
  end
end
