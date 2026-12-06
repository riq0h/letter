# frozen_string_literal: true

require 'rails_helper'

# 保存した本文(リンクにしたHTML)から、編集のための元の文を作る
RSpec.describe StatusSourceText do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:alice) do
    create(:actor, :remote, username: 'alice', domain: 'far.example', ap_id: 'https://far.example/users/alice')
  end

  # 本文が html で、mentioned の相手へのメンションを記録した投稿の元の文
  def source_for(html, mentioned: [])
    status = create(:activity_pub_object, actor: owner, content: 'draft')
    status.update_column(:content, html)
    mentioned.each { |actor| Mention.create!(object: status, actor: actor) }
    described_class.new(status.reload).text
  end

  def mention_link(href, name)
    %(<a href="#{href}" class="h-card u-url mention"><span class="p-nickname">@#{name}</span></a>)
  end

  it 'writes a recorded mention as the acct of the account, even when its server is named differently from the link' do
    ren = create(:actor, :remote, username: 'ren', domain: 'far.example', ap_id: 'https://social.far.example/users/ren')

    expect(source_for("<p>#{mention_link(ren.ap_id, 'ren')} hi</p>", mentioned: [ren])).to eq('@ren@far.example hi')
  end

  it 'makes the handle from the link when the mention was not recorded' do
    expect(source_for("<p>#{mention_link('https://far.example/users/nobody', 'nobody')} hi</p>")).to eq('@nobody@far.example hi')
  end

  # ブロックした相手などは、メンションを記録しない
  it 'writes the acct of the account that the link points to when the mention was not recorded' do
    ren = create(:actor, :remote, username: 'ren', domain: 'far.example', ap_id: 'https://social.far.example/users/ren')

    expect(source_for("<p>#{mention_link(ren.ap_id, 'ren')} hi</p>")).to eq('@ren@far.example hi')
  end

  it 'does not add the domain to an account of this server' do
    expect(source_for("<p>#{mention_link('https://test.example.com/users/owner', 'owner')}</p>")).to eq('@owner')
  end

  it 'reads a mention link whatever the order of its attributes and the elements inside it' do
    html = %(<p><a class="u-url mention" href="https://far.example/users/alice">@<span>alice</span></a></p>)

    expect(source_for(html, mentioned: [alice])).to eq('@alice@far.example')
  end

  it 'turns hashtags, links, line breaks and paragraphs back into text' do
    html = '<p>Tea <a href="https://test.example.com/tags/tea" class="mention hashtag" rel="tag">#<span>tea</span></a> &amp; ' \
           '<a href="https://example.com/a?b=1&amp;c=2" target="_blank" rel="noopener noreferrer">example.com/a?b=1&amp;c=2</a>' \
           '<br>1 &lt; 2</p><p>Next</p>'

    expect(source_for(html)).to eq("Tea #tea & https://example.com/a?b=1&c=2\n1 < 2\n\nNext")
  end

  it 'falls back to the text without tags when the HTML cannot be parsed' do
    expect(source_for("#{'<span>' * 500}deep#{'</span>' * 500}")).to eq('deep')
  end
end
