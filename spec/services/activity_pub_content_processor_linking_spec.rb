# frozen_string_literal: true

require 'rails_helper'

# 受信した本文を保存する前のリンク化。属性値の中は書き換えない
RSpec.describe ActivityPubContentProcessor do
  let(:actor) { create(:actor, :remote) }
  let(:base_url) { Rails.application.config.activitypub.base_url }

  def stored_fragment(content)
    object = create(:activity_pub_object, :remote, actor: actor, content: content)
    Nokogiri::HTML5.fragment(object.reload.content)
  end

  it 'does not rewrite attribute values of a remote post' do
    {
      url: 'x>https://a.example/onmouseover=alert(1)//',
      mention: '> @mallory@host.example',
      hashtag: '> #tag'
    }.each_value do |title|
      fragment = stored_fragment(%(<p><span title="#{title}">hi</span></p>))
      span = fragment.at_css('span')

      expect(span.attribute_nodes.map(&:name)).to eq(['title'])
      expect(span['title']).to eq(title)
      expect(fragment.css('a')).to be_empty
    end
  end

  it 'links URLs, mentions and hashtags in the text of a remote post' do
    fragment = stored_fragment('<p>Read https://news.example/a?x=1&amp;y=2<br>@alice@host.example #topic</p>')

    expect(fragment.css('a').pluck('href')).to eq(
      ['https://news.example/a?x=1&y=2', 'https://host.example/users/alice', "#{base_url}/tags/topic"]
    )
    expect(fragment.at_css('a.hashtag').text).to eq('#topic')
  end

  it 'links a plain-text post without breaking a URL that contains a mention' do
    fragment = stored_fragment("https://social.example/@bob@host.example\n#topic 1 < 2")

    expect(fragment.css('a').pluck('href')).to eq(['https://social.example/@bob@host.example', "#{base_url}/tags/topic"])
    expect(fragment.css('br').size).to eq(1)
    expect(fragment.text).to end_with('1 < 2')
  end
end
