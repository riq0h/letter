# frozen_string_literal: true

require 'rails_helper'

# リンクカードの作者。ページのJSON-LD(NewsArticle・WebPage)の author、無ければ og:author から取り
# (MastodonのLinkDetailsExtractorと同じ)、APIのカードの author_name・author_url に出す
RSpec.describe OgpFetcher do
  let(:page_url) { 'https://news.example/articles/2026/story.html' }

  def serve(head)
    allow_any_instance_of(described_class).to receive(:resolve_host).and_return([IPAddr.new('93.184.216.34')])
    page = OutboundHttp::Response.new(code: 200, body: "<html><head><title>Story</title>#{head}</head></html>")
    allow(OutboundHttp).to receive(:get).and_return(page)
  end

  def parse(head)
    serve(head)
    described_class.fetch(page_url)
  end

  def json_ld(data)
    %(<script type="application/ld+json">#{data.to_json}</script>)
  end

  describe 'reading the author of a page' do
    it 'takes the name and the URL of the author of a news article, resolving a relative URL' do
      data = parse(json_ld('@type' => 'NewsArticle', 'author' => [{ '@type' => 'Person', 'name' => 'Hana Ito', 'url' => '/authors/hana' }]))

      expect(data).to include(author_name: 'Hana Ito', author_url: 'https://news.example/authors/hana')
    end

    it 'takes the author object from a list that also names the author as plain text' do
      author = ['Hana Ito', { '@type' => 'Person', 'name' => 'Hana Ito', 'url' => 'https://news.example/a/hana' }]
      data = parse(json_ld('@type' => 'NewsArticle', 'author' => author))

      expect(data).to include(author_name: 'Hana Ito', author_url: 'https://news.example/a/hana')
    end

    it 'joins the names of several authors and decodes character references in them' do
      data = parse(json_ld('@type' => 'WebPage', 'author' => { 'name' => ['Ren &amp; Co.', 'Sora'] }))

      expect(data[:author_name]).to eq('Ren & Co., Sora')
    end

    it 'skips JSON-LD that cannot be read or is of another type, wrapped in CDATA comments or not' do
      broken = '<script type="application/ld+json">{ broken</script>'
      other = json_ld('@type' => 'Organization', 'author' => { 'name' => 'Not this one' })
      article = { '@type' => 'NewsArticle', 'author' => 'Mio Abe' }.to_json
      wrapped = %(<script type="application/ld+json">//<![CDATA[\n#{article}\n//]]></script>)

      expect(parse("#{broken}#{other}#{wrapped}")[:author_name]).to eq('Mio Abe')
    end

    it 'falls back to og:author when the JSON-LD names no author' do
      data = parse("#{json_ld('@type' => 'NewsArticle', 'headline' => 'Story')}<meta property=\"og:author\" content=\"Kai Mori\">")

      expect(data).to include(author_name: 'Kai Mori', author_url: nil)
    end

    it 'does not keep an author URL that is not http(s)' do
      data = parse(json_ld('@type' => 'NewsArticle', 'author' => { 'name' => 'Yui', 'url' => 'javascript:alert(1)' }))

      expect(data).to include(author_name: 'Yui', author_url: nil)
    end
  end

  describe 'the card of a post', type: :request do
    include ActiveSupport::Testing::TimeHelpers

    let(:owner) { create(:actor, username: 'owner', local: true) }
    let(:status) { create(:activity_pub_object, actor: owner, content: %(<p>read <a href="#{page_url}">#{page_url}</a></p>)) }

    def card
      get "/api/v1/statuses/#{status.id}", headers: bearer_headers_for(owner)
      expect(response).to have_http_status(:ok)
      response.parsed_body['card']
    end

    it 'shows the author of the page, and forgets it when the page no longer names one' do
      serve(json_ld('@type' => 'NewsArticle', 'author' => { 'name' => 'Hana Ito', 'url' => 'https://news.example/authors/hana' }))
      LinkPreview.fetch_or_create(page_url)

      expect(card).to include('title' => 'Story', 'author_name' => 'Hana Ito', 'author_url' => 'https://news.example/authors/hana')

      serve('')
      travel_to(LinkPreview::REFRESH_INTERVAL.from_now + 1.minute) { LinkPreview.fetch_or_create(page_url) }

      expect(card).to include('title' => 'Story', 'author_name' => '', 'author_url' => '')
    end
  end
end
