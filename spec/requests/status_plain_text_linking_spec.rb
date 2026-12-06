# frozen_string_literal: true

require 'rails_helper'

# 自分の投稿の文は、< や > があってもプレーンテキストとして扱い、エスケープしてからリンクにする(Mastodonと同じ)。
# メンションは、英数字・_・/・= の直後の@からは始めない(MastodonのAccount::MENTION_REと同じ)。
# 相手のサーバへの問い合わせ(Search::RemoteResolverService)は差し替える
RSpec.describe 'Linking the plain text of a status', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:remote_resolver) { instance_double(Search::RemoteResolverService) }
  let!(:alice) { remote_actor('alice', 'far.example') }

  before do
    allow(Search::RemoteResolverService).to receive(:new).and_return(remote_resolver)
    allow(remote_resolver).to receive(:resolve_remote_account).and_return(nil)
  end

  def remote_actor(name, domain)
    create(:actor, :remote, username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                            inbox_url: "https://#{domain}/users/#{name}/inbox")
  end

  def create_status(text, params = {})
    post '/api/v1/statuses', params: { status: text }.merge(params), headers: auth
    expect(response).to have_http_status(:created)
    ActivityPubObject.find(response.parsed_body['id'])
  end

  def edit(status, text)
    put "/api/v1/statuses/#{status.id}", params: { status: text }, headers: auth
    expect(response).to have_http_status(:ok)
    status.reload
  end

  def parsed(html)
    Nokogiri::HTML5.fragment(html)
  end

  describe 'text with < and >' do
    it 'keeps the text between < and > of a new status and its line breaks' do
      status = create_status("a<b>c\nA > B and C < D")

      expect(status.content).to eq('<p>a&lt;b&gt;c<br>A &gt; B and C &lt; D</p>')
      [response.parsed_body['content'], status.to_activitypub['content']].each do |html|
        expect(parsed(html).text).to eq('a<b>cA > B and C < D')
        expect(parsed(html).css('br').size).to eq(1)
      end
    end

    it 'keeps the text between < and > of an edited status' do
      status = create_status('first')

      edit(status, "x<i>y</i>\nz")

      expect(status.content).to eq('<p>x&lt;i&gt;y&lt;/i&gt;<br>z</p>')
    end

    it 'shows a link written as HTML in the text as text, without making a mention of it' do
      status = create_status('<a class="mention" href="https://far.example/users/alice">hi</a>')

      html = parsed(status.content)
      # 書かれたURLは、ほかのURLと同じくリンクにする
      expect(html.css('a').pluck('href', 'class')).to eq([['https://far.example/users/alice', 'text-gray-500 hover:text-gray-700 transition-colors']])
      expect(html.text).to eq('<a class="mention" href="far.example/users/alice">hi</a>')
      expect(status.mentions).to be_empty
    end

    it 'links the URLs, mentions and hashtags next to < and >' do
      status = create_status('<3 https://news.example/a?x=1&y=2 #tea @alice@far.example >_<')

      html = parsed(status.content)
      expect(html.css('a').pluck('href')).to eq(['https://news.example/a?x=1&y=2', "#{base_url}/tags/tea", alice.ap_id])
      expect(html.text).to eq('<3 news.example/a?x=1&y=2 #tea @alice >_<')
      expect(status.mentioned_actors).to eq([alice])
      expect(status.tags.pluck(:name)).to eq(['tea'])
    end

    it 'keeps the text as written, < and > included, for search and the page description' do
      public_status = create_status('a<b>c & d')
      # DMは会話を付けるときに保存し直すが、本文は変わらないので、書かれた文のまま
      direct_status = create_status('d<e>f @alice@far.example', visibility: 'direct')

      expect(public_status.reload.content_plaintext).to eq('a<b>c & d')
      expect(direct_status.reload.content_plaintext).to eq('d<e>f @alice@far.example')
    end
  end

  describe 'where a mention can start' do
    it 'does not mention an account written right after a letter, a digit, a slash or an equals sign' do
      status = create_status('mastodon.example/@alice@far.example bob@alice@far.example 1@carol@far.example q=@carol@far.example')

      expect(parsed(status.content).css('a')).to be_empty
      expect(status.mentions).to be_empty
      expect(remote_resolver).not_to have_received(:resolve_remote_account)
    end

    it 'mentions the accounts written right after Japanese text or a parenthesis' do
      bob = remote_actor('bob', 'near.example')

      status = create_status('こんにちは@alice@far.example (@bob@near.example)')

      expect(status.mentioned_actors).to contain_exactly(alice, bob)
      expect(parsed(status.content).css('a.mention').pluck('href')).to eq([alice.ap_id, bob.ap_id])
    end
  end
end
