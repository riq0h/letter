# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPubContentProcessor do
  let(:actor) { create(:actor, local: true, username: 'author') }

  describe '#sync_mentions' do
    it 'does not extract mentions from URLs inside anchor tags' do
      # URL内にメンションの形を含むHTML(外部サービスのプロフィールURLなど)。URLに書かれた相手は既知のアカウント
      create(:actor, :remote, username: 'alice', domain: 'remote.example.com')
      content = '🔗 <a href="https://qbox.example.com/u/@alice@remote.example.com">https://qbox.example.com/u/@alice@remote.example.com</a>'
      object = create(:activity_pub_object, actor: actor, content: content)

      expect(object.mentions).to be_empty
    end

    it 'extracts mentions from plain text outside anchor tags' do
      local_actor = create(:actor, local: true, username: 'testuser')
      content = '<p>Hello @testuser this is a mention</p>'
      object = create(:activity_pub_object, actor: actor, content: content)

      processor = described_class.new(object)
      processor.send(:sync_mentions)

      expect(object.mentions.find_by(actor: local_actor)).to be_present
    end

    it 'extracts mentions outside links while ignoring those inside links' do
      mentioned_actor = create(:actor, :remote, username: 'someone', domain: 'example.com')
      create(:actor, :remote, username: 'other', domain: 'example.com')
      # メンションではないリンクの文字として書かれた、別の既知のアカウントの表記
      content = '<p>@someone@example.com wrote <a href="https://example.com/posts/1">@other@example.com</a></p>'
      object = create(:activity_pub_object, actor: actor, content: content)

      expect(object.mentions.map(&:actor)).to eq([mentioned_actor])
    end
  end

  describe '.mention_link_urls' do
    it 'returns the targets of the mention links, without hashtags and other links' do
      html = '<p><a href="https://far.example/users/alice" class="h-card u-url mention"><span class="p-nickname">@alice</span></a> ' \
             '<a class="u-url mention" href="https://near.example/users/bob">@<span>bob</span></a> ' \
             '<a href="https://test.example.com/tags/tea" class="mention hashtag" rel="tag">#<span>tea</span></a> ' \
             '<a href="https://far.example/users/alice" class="h-card u-url mention">@alice</a> ' \
             '<a href="https://example.com/mention">example.com/mention</a></p>'

      expect(described_class.mention_link_urls(html)).to eq(%w[https://far.example/users/alice https://near.example/users/bob])
    end

    it 'returns nothing for text without links or HTML that cannot be parsed' do
      expect(described_class.mention_link_urls('a mention of @alice@far.example')).to eq([])
      expect(described_class.mention_link_urls(nil)).to eq([])
      expect(described_class.mention_link_urls("#{'<span>' * 500}mention#{'</span>' * 500}")).to eq([])
    end
  end
end
