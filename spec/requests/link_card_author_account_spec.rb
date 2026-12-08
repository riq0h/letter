# frozen_string_literal: true

require 'rails_helper'

# リンクのカードの作者のアカウント(Mastodon 4.3 からの「More from @作者」)。ページの fediverse:creator が名乗る
# アカウントで、そのアカウントの attribution_domains にページのドメイン(か親のドメイン)があるときだけ、
# APIのカードの authors[0].account に出す。他サーバへの通信(ページ・WebFinger・アクターの文書)は差し替える
RSpec.describe 'The author account of a link card', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:local_domain) { Rails.application.config.activitypub.domain }
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:page_url) { 'https://blog.example/2026/12/notes.html' }
  let(:remote_resolver) { instance_double(Search::RemoteResolverService) }

  before do
    allow_any_instance_of(OgpFetcher).to receive(:resolve_host).and_return([IPAddr.new('93.184.216.34')])
    allow_any_instance_of(ActorFetcher).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(nil)
    allow(Search::RemoteResolverService).to receive(:new).and_return(remote_resolver)
    allow(remote_resolver).to receive(:resolve_remote_account).and_return(nil)
  end

  # pages: URL => HTMLの head の中身、または転送先(redirect: URL)
  def serve(pages)
    allow(OutboundHttp).to receive(:get) do |url, **|
      page = pages.fetch(url)
      if page.is_a?(Hash)
        OutboundHttp::Response.new(code: 302, headers: { 'location' => page[:redirect] }, body: '')
      else
        OutboundHttp::Response.new(code: 200, body: "<html><head><title>Notes</title>#{page}</head></html>")
      end
    end
  end

  def creator(handle)
    %(<meta name="fediverse:creator" content="#{handle}">)
  end

  def remote_actor(name, domain, attribution_domains: [])
    create(:actor, :remote, username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                            inbox_url: "https://#{domain}/users/#{name}/inbox", attribution_domains: attribution_domains)
  end

  def actor_document(name, domain, attribution_domains: nil)
    uri = "https://#{domain}/users/#{name}"
    key = { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => OpenSSL::PKey::RSA.new(2048).public_key.to_pem }
    document = { 'id' => uri, 'type' => 'Person', 'preferredUsername' => name, 'inbox' => "#{uri}/inbox",
                 'outbox' => "#{uri}/outbox", 'publicKey' => key }
    attribution_domains ? document.merge('attributionDomains' => attribution_domains) : document
  end

  def post_linking(url, visibility: 'public')
    create(:activity_pub_object, actor: owner, visibility: visibility, content: %(<p>read <a href="#{url}">#{url}</a></p>))
  end

  def card(status = post_linking(page_url), viewer: owner)
    LinkPreview.fetch_or_create(status.content[/href="([^"]+)"/, 1])
    get "/api/v1/statuses/#{status.id}", headers: viewer ? bearer_headers_for(viewer) : {}
    expect(response).to have_http_status(:ok)
    response.parsed_body['card']
  end

  def author_account(card)
    card['authors'].dig(0, 'account')
  end

  it 'shows the account the page names when the account lists the domain of the page, without asking its server' do
    hana = remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    serve(page_url => creator('@hana@far.example'))

    result = card

    expect(result['authors']).to eq([{ 'name' => '', 'url' => '', 'account' => author_account(result) }])
    expect(author_account(result)).to include('id' => hana.id.to_s, 'acct' => 'hana@far.example', 'username' => 'hana')
    expect(result).to include('author_name' => '', 'author_url' => '', 'missing_attribution' => false)
    expect(ActivityPubHttpClient).not_to have_received(:fetch_verified)
    expect(remote_resolver).not_to have_received(:resolve_remote_account)
  end

  it 'accepts a page on a subdomain of a listed domain, and reads the creator from property in any case' do
    hana = remote_actor('hana', 'far.example', attribution_domains: ['Blog.Example'])
    url = 'https://www.blog.example/notes'
    serve(url => '<meta property="Fediverse:Creator" content="hana@FAR.example">')

    expect(author_account(card(post_linking(url)))).to include('id' => hana.id.to_s)
  end

  it 'keeps the name and URL of the author beside the account' do
    remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    data = { '@type' => 'NewsArticle', 'author' => { 'name' => 'Hana Ito', 'url' => 'https://blog.example/about' } }
    serve(page_url => %(#{creator('@hana@far.example')}<script type="application/ld+json">#{data.to_json}</script>))

    result = card

    expect(result['authors'].sole).to include('name' => 'Hana Ito', 'url' => 'https://blog.example/about')
    expect(result).to include('author_name' => 'Hana Ito', 'author_url' => 'https://blog.example/about')
  end

  describe 'a page that names someone who does not list its domain' do
    it 'does not link the account, after reading its document once more' do
      hana = remote_actor('hana', 'far.example', attribution_domains: ['hana.example'])
      document = actor_document('hana', 'far.example', attribution_domains: ['hana.example'])
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(hana.ap_id).and_return(document)
      serve(page_url => creator('@hana@far.example'))

      expect(card['authors']).to eq([])
      expect(ActivityPubHttpClient).to have_received(:fetch_verified).with(hana.ap_id).once
    end

    it 'reads the document of the same account at most once in a while, even for other pages' do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      hana = remote_actor('hana', 'far.example', attribution_domains: ['hana.example'])
      document = actor_document('hana', 'far.example', attribution_domains: ['hana.example'])
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(hana.ap_id).and_return(document)
      other_url = 'https://blog.example/2026/12/more.html'
      serve(page_url => creator('@hana@far.example'), other_url => creator('@hana@far.example'))

      expect(card['authors']).to eq([])
      expect(card(post_linking(other_url))['authors']).to eq([])
      expect(ActivityPubHttpClient).to have_received(:fetch_verified).with(hana.ap_id).once
    end

    it 'does not read the document again from a blocked server that hosts the account' do
      create(:domain_block, actor: owner, domain: 'ap.far.example')
      create(:actor, :remote, username: 'hana', domain: 'far.example', ap_id: 'https://ap.far.example/users/hana',
                              inbox_url: 'https://ap.far.example/users/hana/inbox', server_host: 'ap.far.example')
      serve(page_url => creator('@hana@far.example'))

      expect(card['authors']).to eq([])
      expect(ActivityPubHttpClient).not_to have_received(:fetch_verified)
    end

    it 'links the account when its document now lists the domain' do
      hana = remote_actor('hana', 'far.example')
      document = actor_document('hana', 'far.example', attribution_domains: ['blog.example'])
      allow(ActivityPubHttpClient).to receive(:fetch_verified).with(hana.ap_id).and_return(document)
      serve(page_url => creator('@hana@far.example'))

      expect(author_account(card)).to include('id' => hana.id.to_s)
      expect(hana.reload.attribution_domains).to eq(['blog.example'])
    end

    it 'checks the host that served the page, not the host of the link, so a redirect on a listed site does not lend its name' do
      remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
      link = 'https://blog.example/out?to=https://evil.example/fake'
      serve(link => { redirect: 'https://evil.example/fake' }, 'https://evil.example/fake' => creator('@hana@far.example'))

      result = card(post_linking(link))

      expect(result['title']).to eq('Notes')
      expect(result['authors']).to eq([])
    end
  end

  it 'checks the host that served the page when a short link redirects to the listed site' do
    hana = remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    link = 'https://short.example/x1'
    serve(link => { redirect: page_url }, page_url => creator('@hana@far.example'))

    expect(author_account(card(post_linking(link)))).to include('id' => hana.id.to_s)
  end

  it 'fetches an account it does not know yet and reads the domains from its document' do
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@far.example') do
      RemoteActorRecorder.create!(actor_document('ren', 'far.example', attribution_domains: ['blog.example']))
    end
    serve(page_url => creator('@ren@far.example'))

    expect(author_account(card)).to include('acct' => 'ren@far.example')
  end

  it 'does not take an account that the server of the named handle answered for but its own server does not confirm' do
    aoi = remote_actor('aoi', 'other.example', attribution_domains: ['blog.example'])
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@far.example').and_return(aoi)
    serve(page_url => creator('@ren@far.example'))

    expect(card['authors']).to eq([])
  end

  it 'does not look up accounts on a server that is blocked' do
    create(:domain_block, actor: owner, domain: 'far.example')
    remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    serve(page_url => creator('@hana@far.example'))

    expect(card['authors']).to eq([])
    expect(remote_resolver).not_to have_received(:resolve_remote_account)
  end

  it 'reads only the first fediverse:creator, so an empty first one means no author' do
    remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    serve(page_url => %(<meta name="fediverse:creator" content=" ">#{creator('@hana@far.example')}))

    expect(card['authors']).to eq([])
  end

  describe 'an account of this server' do
    let(:other_user) { create(:actor, username: 'guest', local: true) }

    it 'marks the card as missing attribution for the named account only, while the site is not listed' do
      status = post_linking(page_url)
      serve(page_url => creator("@owner@#{local_domain}"))

      expect(card(status)).to include('authors' => [], 'missing_attribution' => true)
      expect(card(status, viewer: other_user)).to include('missing_attribution' => false)
      expect(card(status, viewer: nil)).not_to have_key('missing_attribution')
    end

    it 'reads the unverified cards again when the site is listed afterwards, and checks the host that served each page' do
      status = post_linking(page_url)
      trap_link = 'https://short.example/x2'
      trap_status = post_linking(trap_link)
      serve(page_url => creator('@owner'), trap_link => { redirect: 'https://evil.example/fake' },
            'https://evil.example/fake' => creator('@owner'))
      expect(card(trap_status)).to include('authors' => [], 'missing_attribution' => true)
      expect(card(status)).to include('authors' => [], 'missing_attribution' => true)

      perform_enqueued_jobs(only: FetchLinkPreviewJob) do
        patch '/api/v1/profile', params: { attribution_domains: ['blog.example', 'short.example'] }.to_json,
                                 headers: bearer_headers_for(owner).merge('Content-Type' => 'application/json')
        expect(response).to have_http_status(:ok)
      end

      expect(author_account(card(status))).to include('id' => owner.id.to_s)
      expect(card(trap_status)).to include('authors' => [], 'missing_attribution' => true)
    end

    it 'shows the account once the site is listed, also when the page names it without a domain' do
      owner.update!(attribution_domains: ['blog.example'])
      serve(page_url => creator('@owner'))

      result = card

      expect(author_account(result)).to include('id' => owner.id.to_s, 'acct' => 'owner')
      expect(result['missing_attribution']).to be(false)
    end
  end

  it 'gives an empty list of authors for a card without any author' do
    serve(page_url => '')

    expect(card).to include('title' => 'Notes', 'authors' => [])
  end

  it 'forgets the account when the page no longer names it' do
    hana = remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    status = post_linking(page_url)
    serve(page_url => creator('@hana@far.example'))
    expect(author_account(card(status))).to include('id' => hana.id.to_s)

    serve(page_url => '')
    travel_to(LinkPreview::REFRESH_INTERVAL.from_now + 1.minute) { LinkPreview.fetch_or_create(page_url) }

    expect(card(status)['authors']).to eq([])
  end

  it 'forgets the account when the account is deleted' do
    hana = remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    status = post_linking(page_url)
    serve(page_url => creator('@hana@far.example'))
    expect(author_account(card(status))).to include('id' => hana.id.to_s)

    hana.destroy!

    expect(card(status)['authors']).to eq([])
  end

  it 'shows the author account in the timelines as well' do
    hana = remote_actor('hana', 'far.example', attribution_domains: ['blog.example'])
    post_linking(page_url)
    serve(page_url => creator('@hana@far.example'))
    LinkPreview.fetch_or_create(page_url)

    get "/api/v1/accounts/#{owner.id}/statuses", headers: bearer_headers_for(owner)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.sole.dig('card', 'authors', 0, 'account')).to include('id' => hana.id.to_s, 'acct' => 'hana@far.example')
  end
end
