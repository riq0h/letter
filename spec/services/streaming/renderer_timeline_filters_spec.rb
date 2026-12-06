# frozen_string_literal: true

require 'rails_helper'

# ストリーミングの公開・タグのストリームは、REST APIのタイムラインと同じ絞り込み(local・remote・only_media)で
# 投稿を選ぶ
RSpec.describe Streaming::Renderer do
  let(:user) { create(:actor) }
  let(:renderer) { described_class.new(user) }
  let(:author) { create(:actor, :remote) }

  def subscription(stream, tag: nil)
    Streaming::Subscription.build(user, %w[read], stream: stream, tag: tag)
  end

  it 'does not send a post whose attachments were all removed to the media streams, as the REST timeline does not show it' do
    status = create(:activity_pub_object, :note, :remote, actor: author)
    create(:media_attachment, object: status, actor: author)
    status.update_column(:ordered_media_attachment_ids, [])

    expect(renderer.timeline_status(subscription('public:media'), status.id)).to be_nil
    expect(renderer.timeline_status(subscription('public:remote:media'), status.id)).to be_nil
    expect(renderer.timeline_status(subscription('public:remote'), status.id)).to be_present
  end

  it 'sends to the local hashtag stream only the posts of this server' do
    tag = create(:tag, name: 'cats')
    remote_status = create(:activity_pub_object, :note, :remote, actor: author)
    local_status = create(:activity_pub_object, :note, actor: create(:actor))
    [remote_status, local_status].each { |status| create(:object_tag, object: status, tag: tag) }

    expect(renderer.timeline_status(subscription('hashtag:local', tag: 'Cats'), local_status.id)).to be_present
    expect(renderer.timeline_status(subscription('hashtag:local', tag: 'Cats'), remote_status.id)).to be_nil
    expect(renderer.timeline_status(subscription('hashtag', tag: 'Cats'), remote_status.id)).to be_present
  end
end
