# frozen_string_literal: true

require 'rails_helper'

# Content-Security-Policy と、その下でも動くページの作り(インラインのイベント属性が無く、
# インラインのスクリプトにはnonceが付き、外部のスクリプトを読まない)
RSpec.describe 'Content-Security-Policy on web pages', type: :request do
  let!(:user) do
    create(:actor, username: 'owner', local: true, password: 'correct-horse-battery',
                   note: 'hello #ruby', fields: [{ 'name' => 'Site', 'value' => 'https://site.example/' }].to_json)
  end
  let!(:post_object) { create(:activity_pub_object, actor: user, content: 'see https://news.example/article #ruby') }
  let(:remote_actor) { create(:actor, :remote, username: 'visitor') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback',
                                    scopes: 'read write', confidential: false)
  end

  before do
    # リンクのプレビューは、保存済みのものを使う(描画の途中で取得しに行かせない)
    LinkPreview.create!(url: 'https://news.example/article', title: 'Article', image: 'https://news.example/image.png')
    create(:activity_pub_object, :remote, actor: remote_actor, in_reply_to_ap_id: post_object.ap_id,
                                          content: '<p>reply <img src="https://tracker.example/p.gif"></p>')
  end

  def login
    post '/login', params: { username: 'owner', password: 'correct-horse-battery' }
  end

  def policy
    response.headers['Content-Security-Policy'].to_s.split(';').to_h do |directive|
      name, *sources = directive.split
      [name, sources]
    end
  end

  def document
    response.parsed_body
  end

  def nonce
    policy['script-src'].grep(/\A'nonce-/).first.to_s[/'nonce-(.+)'/, 1]
  end

  # ポリシーに止められるものがページに無いこと
  def expect_page_to_satisfy_policy
    expect(response).to have_http_status(:ok)
    expect(policy['default-src']).to eq(["'none'"])
    expect(nonce).to be_present
    expect(policy['script-src']).to contain_exactly("'self'", "'nonce-#{nonce}'")

    document.tap { |doc| expect_markup_to_satisfy_policy(doc) }
  end

  def expect_markup_to_satisfy_policy(doc)
    expect(doc.xpath('//@*[starts-with(name(), "on")] | //a[starts-with(@href, "javascript:")]')).to be_empty
    expect(doc.css('script[src]').pluck('src')).to all(start_with('/'))
    # 構造化データ(application/ld+json)は実行されないデータで、ポリシーの対象にならない
    expect(doc.css('script:not([src]):not([type="application/ld+json"])').pluck('nonce')).to all(eq(nonce))
    expect(doc.css('link[rel="stylesheet"]').pluck('href')).to all(start_with('/').or(start_with('https://fonts.bunny.net/')))
  end

  describe 'the policy' do
    it 'is sent with pages, denies by default and allows only what the pages use' do
      get '/'

      expect(policy).to include(
        'default-src' => ["'none'"], 'base-uri' => ["'none'"], 'frame-ancestors' => ["'none'"], 'form-action' => ["'self'"],
        'connect-src' => ["'self'"], 'img-src' => ["'self'", 'data:', 'blob:', 'https:'],
        'font-src' => ["'self'", 'https://fonts.bunny.net']
      )
      expect(policy['style-src']).to contain_exactly("'self'", "'unsafe-inline'", 'https://fonts.bunny.net')
      expect(response.headers['Content-Security-Policy-Report-Only']).to be_nil
    end

    it 'is sent with API responses too' do
      get '/api/v1/instance'

      expect(policy['default-src']).to eq(["'none'"])
    end

    it 'uses a different nonce for each response' do
      get '/'
      first = nonce
      get '/'

      expect(nonce).not_to eq(first)
    end
  end

  describe 'public pages' do
    it 'renders the home page with the import map carrying the nonce and no inline script' do
      get '/'
      doc = expect_page_to_satisfy_policy

      expect(doc.at_css('script[type="importmap"]')['nonce']).to eq(nonce)
      expect(doc.css('script:not([src])').pluck('type')).to contain_exactly('importmap', 'module')
      expect(doc.at_css('[data-controller="image-fallback"] img[data-action="error->image-fallback#hide"]')['src'])
        .to eq('https://news.example/image.png')
    end

    it 'renders the profile page' do
      get '/@owner'
      doc = expect_page_to_satisfy_policy

      expect(doc.css('a.hashtag').pluck('href')).to include("#{Rails.application.config.activitypub.base_url}/tags/ruby")
      expect(response.body).to include('https://site.example/')
    end

    it 'renders a post page, with the reply limited to the allowlist' do
      get "/@owner/#{post_object.id}"
      doc = expect_page_to_satisfy_policy

      expect(response.body).to include('reply')
      expect(doc.css('img[src^="https://tracker.example"]')).to be_empty
    end

    it 'renders the tag page, the search page and the login page' do
      ['/tags/ruby', '/search/index?q=see', '/login'].each do |path|
        get path
        expect_page_to_satisfy_policy
      end
    end

    it 'lets other sites frame the embed page, and gives its script the nonce' do
      get "/@owner/#{post_object.id}/embed"
      doc = expect_page_to_satisfy_policy

      expect(policy).not_to have_key('frame-ancestors')
      expect(doc.css('script:not([src])').size).to eq(2)
    end

    # 埋め込みはStimulusを読まないので、読み込めなかったリンクプレビューの画像の枠は、ページ自身のスクリプトが隠す
    it 'hides the box of a link preview image that fails to load on the embed page without Stimulus' do
      get "/@owner/#{post_object.id}/embed"
      doc = document

      expect(doc.css('[data-controller~="image-fallback"] img[data-image-fallback-target~="image"]').size).to eq(1)
      expect(doc.css('script[type="importmap"], script[type="module"]')).to be_empty
      handler = doc.css('head script:not([src])').map(&:text).find { |script| script.include?("addEventListener('error'") }
      expect(handler).to include('data-image-fallback-target', 'image-fallback', "style.display = 'none'")
      expect(handler).to match(/\},\s*true\);/)
    end
  end

  describe 'the login page' do
    it 'does not restrict where the form may be redirected, and submits without Turbo' do
      get '/login'

      expect(policy).not_to have_key('form-action')
      expect(document.at_css('form[action="/login"]')['data-turbo']).to eq('false')
    end

    it 'is always loaded as a full page, so that its own policy applies' do
      get '/login'

      expect(document.at_css('head meta[name="turbo-visit-control"]')['content']).to eq('reload')
    end
  end

  describe 'settings pages' do
    before { login }

    it 'renders the settings page with the behaviour wired by data attributes' do
      get '/config'
      doc = expect_page_to_satisfy_policy

      expect(doc.css('[data-controller="image-preview"] input[type="file"][data-image-preview-target="input"]').size).to eq(2)
      expect(doc.css('[data-controller="profile-links"] [data-profile-links-target="item"]').size).to eq(1)
      expect(doc.at_css('[data-controller="profile-links"] button[data-action="profile-links#add"]')).to be_present
      expect(doc.at_css('[data-controller="color-preview"] input[data-action="input->color-preview#update"]')).to be_present
    end

    it 'renders the custom emoji pages' do
      emoji = build(:custom_emoji, shortcode: 'blob_wave')
      emoji.image.attach(io: StringIO.new('dummy'), filename: 'blob_wave.png', content_type: 'image/png')
      emoji.save!

      get '/config/custom_emojis'
      doc = expect_page_to_satisfy_policy
      expect(doc.at_css('[data-controller="bulk-select"] input[type="submit"][data-action="click->bulk-select#confirm"]')).to be_present
      expect(doc.css('select[data-controller="auto-submit"]')).not_to be_empty

      get '/config/custom_emojis/new'
      doc = expect_page_to_satisfy_policy
      expect(doc.at_css('form[data-controller="emoji-preview"] input[data-emoji-preview-target="shortcode"]')).to be_present

      get "/config/custom_emojis/#{emoji.id}/edit"
      doc = expect_page_to_satisfy_policy
      expect(doc.at_css('form[data-controller="emoji-preview"]')['data-emoji-preview-fallback-value']).to eq('blob_wave')
    end

    it 'renders the relay page' do
      get '/config/relays'
      expect_page_to_satisfy_policy
    end
  end

  describe 'OAuth pages' do
    let(:authorize_params) do
      { client_id: application.uid, redirect_uri: application.redirect_uri, response_type: 'code', scope: 'read' }
    end

    before { login }

    it 'renders the authorization page with the compiled stylesheet and no script from another site' do
      get '/oauth/authorize', params: authorize_params
      doc = expect_page_to_satisfy_policy

      expect(response.body).to include('Client')
      expect(response.body).not_to include('cdn.tailwindcss.com', 'fonts.googleapis.com', 'fonts.gstatic.com')
      expect(doc.css('link[rel="stylesheet"]').pluck('href').grep(/\A\/assets\/tailwind/)).not_to be_empty
      expect(doc.css('script[src]')).to be_empty
    end

    it 'does not restrict where the authorization form may be redirected' do
      get '/oauth/authorize', params: authorize_params

      expect(policy).to include('default-src' => ["'none'"])
      expect(policy).not_to have_key('form-action')
    end

    it 'renders the authorization code page with a script carrying the nonce' do
      get '/oauth/authorize/native', params: { code: 'abc123' }
      doc = expect_page_to_satisfy_policy

      expect(doc.at_css('#authorization_code').text.strip).to eq('abc123')
      expect(doc.at_css('button#copy_authorization_code')).to be_present
    end

    it 'renders the authorized applications page with a confirmation by data attribute' do
      Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read')

      get '/oauth/authorized_applications'
      doc = expect_page_to_satisfy_policy

      expect(doc.at_css('input[type="submit"][data-confirm-message]')).to be_present
    end
  end
end
