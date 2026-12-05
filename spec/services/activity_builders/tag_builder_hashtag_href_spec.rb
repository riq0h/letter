# frozen_string_literal: true

require 'rails_helper'

# 投稿の文書のHashtagのhrefは、本文のタグのリンクと同じく、名前をURLに使える形にして入れる
# (Mastodonの ActivityPub::HashtagSerializer の tag_url と同じ)
RSpec.describe ActivityBuilders::TagBuilder do
  let(:post) { create(:activity_pub_object, content: '<p>hello</p>') }

  def hashtag_href(name)
    tag = Tag.find_or_create_by_display_name(name)
    ObjectTag.create!(object: post, tag: tag)
    described_class.new(post.reload).build.find { |item| item['type'] == 'Hashtag' }['href']
  end

  it 'percent-encodes a Japanese tag name in the href' do
    expect(hashtag_href('日本語')).to eq("#{Rails.application.config.activitypub.base_url}/tags/%E6%97%A5%E6%9C%AC%E8%AA%9E")
  end

  it 'leaves an ASCII tag name as it is' do
    expect(hashtag_href('letter')).to eq("#{Rails.application.config.activitypub.base_url}/tags/letter")
  end
end
