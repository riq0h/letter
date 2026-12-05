# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿のtagにあるハッシュタグは、Mastodonと同じく名前を正規化して受け取る
RSpec.describe CreateActivityOrganizer do
  let(:sender) { create(:actor, :remote, domain: 'example.com', ap_id: 'https://example.com/users/sender') }

  before { create(:follow, :accepted, actor: create(:actor, local: true), target_actor: sender) }

  def create_with_tags(tags)
    activity = {
      'type' => 'Create',
      'object' => {
        'id' => 'https://example.com/posts/1',
        'type' => 'Note',
        'content' => '<p>tags only in the tag array</p>',
        'published' => '2026-12-01T00:00:00Z',
        'tag' => tags
      }
    }
    described_class.call(activity, sender).object
  end

  it 'normalizes hashtag names instead of rejecting them, and skips names without a letter' do
    tags = [
      { 'type' => 'Hashtag', 'name' => '#Ruby' },
      { 'type' => 'Hashtag', 'name' => '#ラーメン。' },
      { 'type' => 'Hashtag', 'name' => '#foo-' },
      { 'type' => 'Hashtag', 'name' => '#123' },
      { 'type' => 'Hashtag', 'name' => { 'unexpected' => 'value' } }
    ]
    object = create_with_tags(tags)

    expect(object.tags.pluck(:name)).to contain_exactly('ruby', 'ラーメン', 'foo')
    expect(object.tags.find_by(name: 'ruby').display_name).to eq('Ruby')
  end
end
