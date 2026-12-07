# frozen_string_literal: true

require 'rails_helper'

# 他サーバのHTMLは生のまま保存している。Mastodon互換のクライアントは受け取ったHTMLをそのままDOMに入れるので、
# APIで返すときに許可リストへ絞る
RSpec.describe 'Remote HTML in API responses' do # rubocop:disable RSpec/DescribeClass
  let(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:hostile_html) do
    '<p>hello<img src="x" onerror="alert(1)"><script>alert(2)</script> <a href="javascript:alert(3)">click</a> ' \
      '<span class="fixed inset-0" style="color:red" onmouseover="alert(4)">styled</span></p>'
  end
  let(:field_value) { %(<a href="https://remote.example.com/" onclick="alert(5)">site</a>#{hostile_html}) }
  let(:author) do
    create(:actor, :remote, username: 'mallory', note: hostile_html, fields: [{ name: 'site', value: field_value }].to_json)
  end

  def remote_status(content)
    status = create(:activity_pub_object, :remote, actor: author)
    # 他サーバからの編集(Update)と同じく、保存時の加工を通さない本文
    status.update_column(:content, content)
    status
  end

  def expect_harmless(html)
    elements = Nokogiri::HTML5.fragment(html).css('*')

    expect(elements.map(&:name)).not_to include('img', 'script', 'style')
    expect(html).not_to include('alert(2)')
    expect_harmless_attributes(elements)
  end

  def expect_harmless_attributes(elements)
    expect(elements.flat_map { |node| node.attribute_nodes.map(&:name) }.uniq - %w[href rel target class translate]).to be_empty
    expect(elements.filter_map { |node| node['href'] }.grep_v(/\Ahttps?:/)).to be_empty
    expect(elements.flat_map { |node| node['class'].to_s.split }).not_to include('fixed', 'inset-0')
  end

  describe Api::V1::StatusesController, type: :controller do
    before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

    it 'sanitizes the content of a remote status' do
      get :show, params: { id: remote_status(hostile_html).id }

      content = response.parsed_body['content']
      expect_harmless(content)
      expect(Nokogiri::HTML5.fragment(content).text).to include('hello', 'click', 'styled')
    end

    it 'sanitizes a remote status stored through the normal processing' do
      status = create(:activity_pub_object, :remote, actor: author, content: "#{hostile_html} https://b.example/page")
      get :show, params: { id: status.id }

      content = response.parsed_body['content']
      expect_harmless(content)
      expect(Nokogiri::HTML5.fragment(content).css('a').pluck('href')).to eq(['https://b.example/page'])
    end

    it 'keeps gemini: and magnet: links of a remote status and removes a javascript: link' do
      magnet = 'magnet:?xt=urn:btih:c12fe1c06bba254a9dc9f519b335aa7c1367a88a&dn=notes'
      status = remote_status('<p><a href="gemini://capsule.example/log.gmi">capsule</a> ' \
                             "<a href=\"#{CGI.escapeHTML(magnet)}\">notes</a> <a href=\"javascript:alert(3)\">click</a></p>")
      get :show, params: { id: status.id }

      content = Nokogiri::HTML5.fragment(response.parsed_body['content'])
      expect(content.css('a').map { |link| [link.text, link['href']] })
        .to eq([['capsule', 'gemini://capsule.example/log.gmi'], ['notes', magnet]])
      expect(content.css('a').pluck('rel', 'target').uniq).to eq([['nofollow noopener', '_blank']])
      expect(content.text).to eq('capsule notes click')
    end

    it 'shows the math of a remote status as TeX' do
      math = '<math onclick="alert(1)"><semantics><mrow><msup><mi>x</mi><mi>n</mi></msup><mo>+</mo><mi>y</mi></mrow>' \
             '<annotation encoding="application/x-tex">x^n+y &lt; <a href="javascript:alert(3)">z</a></annotation></semantics></math>'
      get :show, params: { id: remote_status("<p>so #{math} holds</p>").id }

      content = response.parsed_body['content']
      expect_harmless(content)
      expect(Nokogiri::HTML5.fragment(content).css('*').map(&:name)).to eq(['p'])
      expect(Nokogiri::HTML5.fragment(content).text).to eq('so $x^n+y < z$ holds')
    end

    it 'sanitizes the edit history of a remote status' do
      get :history, params: { id: remote_status(hostile_html).id }

      expect_harmless(response.parsed_body.first['content'])
    end

    it 'sanitizes the content of a quoted remote status' do
      quoting = create(:activity_pub_object, actor: user, content: 'look')
      QuotePost.create!(actor: user, object: quoting, quoted_object: remote_status(hostile_html), ap_id: "#{quoting.ap_id}#quote")
      get :show, params: { id: quoting.id }

      quote = response.parsed_body['quote']
      expect(quote['state']).to eq('accepted')
      expect_harmless(quote['quoted_status']['content'])
    end

    it 'sanitizes the note and the fields of the remote author' do
      get :show, params: { id: remote_status('<p>hi</p>').id }

      account = response.parsed_body['account']
      expect_harmless(account['note'])
      expect_harmless(account['fields'].first['value'])
      expect(Nokogiri::HTML5.fragment(account['fields'].first['value']).at_css('a')['href']).to eq('https://remote.example.com/')
    end

    it 'does not link inside attribute values' do
      mentioned = create(:actor, :remote, username: 'alice', domain: 'host.example', ap_id: 'https://host.example/users/alice')
      status = remote_status('<p><a href="https://a.example/" class="h-x>https://b.example/onmouseover=alert(1)// @alice@host.example #cats">x</a> ' \
                             '<span lang="> https://c.example/ @alice@host.example #cats">y</span></p>')
      status.mentions.create!(actor: mentioned)
      status.tags << Tag.find_or_create_by_display_name('cats')
      get :show, params: { id: status.id }

      content = response.parsed_body['content']
      fragment = Nokogiri::HTML5.fragment(content)
      expect_harmless(content)
      expect(fragment.css('a').pluck('href')).to eq(['https://a.example/'])
      expect(fragment.at_css('span').attribute_nodes).to be_empty
    end

    it 'keeps mentions, hashtags, the quote fallback, ruby text and emoji shortcodes' do
      html = '<p class="quote-inline">RE: <a href="https://remote.example.com/1">remote.example.com/1</a></p>' \
             '<p><span class="h-card" translate="no"><a href="https://remote.example.com/@alice" class="u-url mention">' \
             '@<span>alice</span></a></span> ' \
             '<a href="https://remote.example.com/tags/cats" class="mention hashtag" rel="tag">#<span>cats</span></a> ' \
             '<ruby>漢字<rt>かんじ</rt></ruby> ' \
             '<img src="https://remote.example.com/blobcat.png" alt=":blobcat:" class="custom-emoji"> https://b.example/page</p>'
      get :show, params: { id: remote_status(html).id }

      fragment = Nokogiri::HTML5.fragment(response.parsed_body['content'])
      expect(fragment.at_css('p.quote-inline a')['href']).to eq('https://remote.example.com/1')
      expect(fragment.at_css('span.h-card[translate="no"] a.u-url.mention')['href']).to eq('https://remote.example.com/@alice')
      expect(fragment.at_css('a.mention.hashtag')['rel'].split).to include('tag')
      expect(fragment.at_css('ruby rt').text).to eq('かんじ')
      expect(fragment.css('img')).to be_empty
      expect(fragment.text).to include(':blobcat:')
      expect(fragment.css('a').last['href']).to eq('https://b.example/page')
    end

    it 'adds links without presentation classes' do
      get :show, params: { id: remote_status('<p>see https://b.example/page www.c.example</p>').id }

      content = response.parsed_body['content']
      expect(content).to eq(
        '<p>see <a href="https://b.example/page" rel="nofollow noopener" target="_blank">b.example/page</a> ' \
        '<a href="https://www.c.example" rel="nofollow noopener" target="_blank">www.c.example</a></p>'
      )
    end

    it 'does not split an unlinked URL at a mention or a hashtag inside it' do
      mentioned = create(:actor, :remote, username: 'alice', domain: 'host.example', ap_id: 'https://host.example/users/alice')
      status = remote_status('<p>https://x.example/page#cats https://m.example/@alice@host.example/1 @alice@host.example #cats</p>')
      status.mentions.create!(actor: mentioned)
      status.tags << Tag.find_or_create_by_display_name('cats')
      get :show, params: { id: status.id }

      fragment = Nokogiri::HTML5.fragment(response.parsed_body['content'])
      expect(fragment.css('a').pluck('href')).to eq(
        ['https://x.example/page#cats', 'https://m.example/@alice@host.example/1', mentioned.ap_id,
         "#{Rails.application.config.activitypub.base_url}/tags/cats"]
      )
      expect(fragment.css('a').map { |link| link['rel'].split.last(2) }.uniq).to eq([%w[nofollow noopener]])
    end

    it 'links many mentions and hashtags' do
      actors = Array.new(60) do |index|
        create(:actor, :remote, username: "friend#{index}", domain: 'host.example', ap_id: "https://host.example/users/friend#{index}")
      end
      tags = Array.new(30) { |index| Tag.find_or_create_by_display_name("Topic#{index}") }
      text = (actors.map { |actor| "@#{actor.username}@host.example" } + tags.map { |tag| "##{tag.display_name}" }).join(' ')
      status = remote_status("<p>#{text}</p>")
      actors.each { |actor| status.mentions.create!(actor: actor) }
      status.tags << tags
      get :show, params: { id: status.id }

      fragment = Nokogiri::HTML5.fragment(response.parsed_body['content'])
      expect(fragment.css('a.h-card.mention').pluck('href')).to eq(actors.map(&:ap_id))
      expect(fragment.css('a.mention.hashtag').map(&:text)).to eq(tags.map { |tag| "##{tag.display_name}" })
      expect(fragment.text).to eq((actors.map { |actor| "@#{actor.username}" } + tags.map { |tag| "##{tag.display_name}" }).join(' '))
    end

    it 'keeps the links of a local status' do
      mentioned = create(:actor, :remote, username: 'alice', domain: 'host.example', ap_id: 'https://host.example/users/alice')
      status = create(:activity_pub_object, actor: user, content: "hi @alice@host.example #cats https://b.example/page\nbye")
      get :show, params: { id: status.id }

      fragment = Nokogiri::HTML5.fragment(response.parsed_body['content'])
      expect(fragment.css('a').pluck('href')).to eq(
        [mentioned.ap_id, "#{Rails.application.config.activitypub.base_url}/tags/cats", 'https://b.example/page']
      )
      expect(fragment.at_css('a.mention.hashtag').text).to eq('#cats')
      expect(fragment.css('br').size).to eq(1)
    end
  end

  describe Streaming::Renderer do
    it 'sanitizes the content of a streamed status' do
      payload = described_class.new(user).status(remote_status(hostile_html).id)

      expect_harmless(JSON.parse(payload)['content'])
    end
  end

  describe Api::V2::SearchController, type: :controller do
    before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

    it 'sanitizes the content of a search result and the account of its author' do
      status = remote_status("#{hostile_html}<img src=\"https://t.example/p.gif\">")
      allow(SearchInteractor).to receive(:search)
        .and_return(SearchInteractor::Result.new(success: true, results: { accounts: [author], statuses: [status], hashtags: [] }))

      get :index, params: { q: status.ap_id }

      expect_harmless(response.parsed_body['statuses'].first['content'])
      expect_harmless(response.parsed_body['accounts'].first['note'])
      expect_harmless(response.parsed_body['accounts'].first['fields'].first['value'])
    end
  end

  describe Api::V1::AccountsController, type: :controller do
    before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

    it 'sanitizes the note and the fields of a remote account' do
      get :show, params: { id: author.id }

      expect_harmless(response.parsed_body['note'])
      expect_harmless(response.parsed_body['fields'].first['value'])
      expect(Nokogiri::HTML5.fragment(response.parsed_body['note']).text).to include('hello', 'click', 'styled')
    end
  end
end
