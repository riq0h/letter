# frozen_string_literal: true

require 'rails_helper'

# Webページを返すURLから、そのページが示すActivityPubの文書を1段だけたどる(URLの検索で使う取得)
RSpec.describe ActivityPubHttpClient do
  let(:client) { described_class.new }
  let(:page_url) { 'https://blog.example/2026/hello' }
  let(:note_url) { 'https://blog.example/ap/notes/1' }
  let(:requests) { [] }

  def page(head = '', headers: {})
    OutboundHttp::Response.new(code: 200, headers: { 'Content-Type' => 'text/html; charset=utf-8' }.merge(headers),
                               body: "<!DOCTYPE html><html><head><title>Hello</title>#{head}</head><body>hello</body></html>")
  end

  def document(id)
    OutboundHttp::Response.new(code: 200, headers: { 'Content-Type' => 'application/activity+json' },
                               body: { 'id' => id, 'type' => 'Note' }.to_json)
  end

  # URLごとに決まった応答を返すサーバ。署名の有無にかかわらず同じものを返す
  def serve(responses)
    allow(OutboundHttp).to receive(:get) do |url, **|
      requests << url
      responses.fetch(url) { OutboundHttp::Response.new(code: 404) }
    end
  end

  def fetch(url = page_url)
    client.fetch_verified(url, follow_alternate: true)
  end

  before do
    allow(client).to receive(:resolve_host) do |host|
      [IPAddr.new(host)]
    rescue IPAddr::InvalidAddressError
      [IPAddr.new('93.184.216.34')]
    end
  end

  it 'follows the <link rel="alternate"> of a web page to the ActivityPub document' do
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}">)),
          note_url => document(note_url))

    expect(fetch).to include('id' => note_url, 'type' => 'Note')
    expect(requests).to eq([page_url, note_url])
  end

  it 'accepts a link typed as ld+json with the ActivityStreams profile, among other alternates' do
    head = <<~HTML
      <link rel="alternate" type="application/rss+xml" href="/feed.xml">
      <link rel="stylesheet" href="/site.css">
      <link rel="alternate nofollow" type='application/ld+json; profile="https://www.w3.org/ns/activitystreams"' href="#{note_url}">
    HTML
    serve(page_url => page(head), note_url => document(note_url))

    expect(fetch).to include('id' => note_url)
  end

  it 'resolves a relative link against the URL that answered' do
    serve('https://blog.example/hello' => OutboundHttp::Response.new(code: 301, headers: { 'Location' => page_url }),
          page_url => page('<link rel="alternate" type="application/activity+json" href="../ap/notes/1">'),
          note_url => document(note_url))

    expect(fetch('https://blog.example/hello')).to include('id' => note_url)
  end

  it 'reads the Link header first' do
    link = [%(<https://blog.example/feed>; rel="alternate"; type="application/rss+xml"),
            %(<#{note_url}>; rel="alternate"; type="application/activity+json")].join(', ')
    serve(page_url => page('<link rel="alternate" type="application/activity+json" href="https://blog.example/ap/notes/other">',
                           headers: { 'Link' => link }),
          note_url => document(note_url))

    expect(fetch).to include('id' => note_url)
    expect(requests).to eq([page_url, note_url])
  end

  it 'reads the page when the Link header shows only other alternates' do
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}">),
                           headers: { 'Link' => %(<https://blog.example/feed>; rel="alternate"; type="application/rss+xml") }),
          note_url => document(note_url))

    expect(fetch).to include('id' => note_url)
  end

  it "tries the page's link when the document in the Link header cannot be fetched" do
    stale = 'https://blog.example/ap/notes/old'
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}">),
                           headers: { 'Link' => %(<#{stale}>; rel="alternate"; type="application/activity+json") }),
          note_url => document(note_url))

    expect(fetch).to include('id' => note_url)
    expect(requests).to eq([page_url, stale, note_url])
  end

  it 'does not take a link holding a line break, nor write it to the log' do
    log = StringIO.new
    allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log))
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}&#10;forged line">)))

    expect(fetch).to be_nil
    expect(requests).to eq([page_url])
    expect(log.string).not_to include('forged line')
  end

  it 'reads a Link header whose type carries the ActivityStreams profile' do
    link = %(<#{note_url}>; rel=alternate; type="application/ld+json; profile=\\"https://www.w3.org/ns/activitystreams\\"")
    serve(page_url => page(headers: { 'Link' => link }), note_url => document(note_url))

    expect(fetch).to include('id' => note_url)
  end

  it 'does not accept a linked document that names another id' do
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}">)),
          note_url => document('https://blog.example/ap/notes/2'),
          'https://blog.example/ap/notes/2' => document('https://blog.example/ap/notes/2'))

    expect(fetch).to be_nil
    expect(requests).to eq([page_url, note_url])
  end

  it 'does not follow a redirect from the linked document' do
    moved = 'https://elsewhere.example/notes/1'
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}">)),
          note_url => OutboundHttp::Response.new(code: 302, headers: { 'Location' => moved }),
          moved => document(moved))

    expect(fetch).to be_nil
    expect(requests).not_to include(moved)
  end

  it 'stops when the linked URL is a web page again' do
    second = 'https://blog.example/ap/notes/1.html'
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{second}">)),
          second => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}">)),
          note_url => document(note_url))

    expect(fetch).to be_nil
    expect(requests).not_to include(note_url)
  end

  it 'does not request a link to an internal address' do
    serve(page_url => page('<link rel="alternate" type="application/activity+json" href="http://127.0.0.1:9200/notes/1">'))

    expect(fetch).to be_nil
    expect(requests).to eq([page_url])
  end

  it 'does not follow the link in fetches that did not ask for it' do
    serve(page_url => page(%(<link rel="alternate" type="application/activity+json" href="#{note_url}">)),
          note_url => document(note_url))

    expect(client.fetch_verified(page_url)).to be_nil
    expect(requests).not_to include(note_url)
  end

  context 'with a server that answers unsigned requests with a web page' do
    let(:actor_url) { 'https://closed.example/users/kai' }
    let(:profile_url) { 'https://closed.example/@kai' }
    let(:profile_page) { page(%(<link rel="alternate" type="application/activity+json" href="#{actor_url}">)) }

    before do
      create(:actor, local: true)
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(OutboundHttp).to receive(:get) do |url, headers:, **|
        signed = headers.key?('Signature')
        requests << [url, signed ? :signed : :unsigned]
        next profile_page unless signed

        url == actor_url ? document(actor_url) : OutboundHttp::Response.new(code: 404)
      end
    end

    it 'fetches the linked document with a signature' do
      expect(fetch(profile_url)).to include('id' => actor_url)
      expect(requests).to eq([[profile_url, :unsigned], [actor_url, :unsigned], [actor_url, :signed]])
    end

    it 'asks the same URL again with a signature when the page links to itself' do
      expect(fetch(actor_url)).to include('id' => actor_url)
      expect(requests).to eq([[actor_url, :unsigned], [actor_url, :signed]])
    end

    context 'when only the page shown to signed requests links the document' do
      before do
        allow(OutboundHttp).to receive(:get) do |url, headers:, **|
          signed = headers.key?('Signature')
          requests << [url, signed ? :signed : :unsigned]
          case url
          when actor_url then signed ? document(actor_url) : page
          when profile_url then signed ? profile_page : page
          else OutboundHttp::Response.new(code: 404)
          end
        end
      end

      it 'follows the link in the page fetched again with a signature' do
        expect(fetch(profile_url)).to include('id' => actor_url)
        expect(requests).to eq([[profile_url, :unsigned], [profile_url, :signed], [actor_url, :unsigned], [actor_url, :signed]])
      end

      it 'follows the link when the server is known to need signatures' do
        expect(fetch(actor_url)).to include('id' => actor_url)
        requests.clear

        expect(fetch(profile_url)).to include('id' => actor_url)
        expect(requests).to eq([[profile_url, :signed], [actor_url, :signed]])
      end
    end
  end
end
