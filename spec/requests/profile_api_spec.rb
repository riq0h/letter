# frozen_string_literal: true

require 'rails_helper'

# プロフィールの編集のAPI(Mastodon 4.6の /api/v1/profile)。クライアントは返った値を編集欄に入れて
# 送り返すので、表示用のAccountと違い、入力したままの文字と、設定した画像だけを返す
RSpec.describe 'Profile API', type: :request do
  include ActiveJob::TestHelper

  let(:user) do
    create(:actor, username: 'owner', display_name: 'Owner', note: "Tea & cake\nhttps://tea.example",
                   fields: [{ 'name' => 'Site', 'value' => 'https://site.example' }].to_json)
  end
  let(:auth) { bearer_headers_for(user, scopes: 'read write') }
  let(:png) { Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png') }

  def attach_images
    user.attach_avatar_with_folder(io: Rails.root.join('spec/fixtures/files/test_image.png').open('rb'),
                                   filename: 'face.png', content_type: 'image/png')
    ActorImageProcessor.new(user).attach_header_with_folder(io: Rails.root.join('spec/fixtures/files/test_image.png').open('rb'),
                                                            filename: 'sky.png', content_type: 'image/png')
  end

  describe 'GET /api/v1/profile' do
    it 'returns the text as it was typed, and no image when none is set' do
      get '/api/v1/profile', headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        'id' => user.id.to_s, 'display_name' => 'Owner', 'note' => "Tea & cake\nhttps://tea.example",
        'fields' => [{ 'name' => 'Site', 'value' => 'https://site.example', 'verified_at' => nil }],
        'avatar' => nil, 'avatar_static' => nil, 'avatar_description' => '',
        'header' => nil, 'header_static' => nil, 'header_description' => '',
        'locked' => false, 'bot' => false, 'discoverable' => true, 'indexable' => false, 'hide_collections' => false,
        'show_media' => true, 'show_media_replies' => true, 'show_featured' => true,
        'attribution_domains' => [], 'featured_tags' => []
      )
    end

    it 'also returns the note and the fields as they are displayed' do
      get '/api/v1/profile', headers: auth

      expect(response.parsed_body['formatted_note']).to include('<a href="https://tea.example"')
      expect(response.parsed_body['formatted_fields'].first['value']).to include('<a href="https://site.example"')
    end

    it 'returns the images that are set, with their descriptions' do
      attach_images
      user.update!(avatar_description: 'A cup of tea', header_description: 'A tea field')

      get '/api/v1/profile', headers: auth

      body = response.parsed_body
      expect(body['avatar']).to start_with('http').and eq(body['avatar_static'])
      expect(body['header']).to start_with('http').and eq(body['header_static'])
      expect(body).to include('avatar_description' => 'A cup of tea', 'header_description' => 'A tea field')
    end

    it 'lists the featured tags' do
      user.featured_tags.create!(tag: create(:tag, name: 'tea'))

      get '/api/v1/profile', headers: auth

      expect(response.parsed_body['featured_tags'].pluck('name')).to eq(['tea'])
    end

    it 'needs a token' do
      get '/api/v1/profile'

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'updating' do
    # Phanpy(masto.js)は PUT とmultipartで送る。補足情報は fields_attributes[0][name] の形
    it 'saves what a client sends with PUT as form data, and returns the profile' do
      put '/api/v1/profile',
          params: { display_name: 'New name', note: 'New note', avatar: png, avatar_description: 'A cup of tea',
                    fields_attributes: { '0' => { name: 'Blog', value: 'https://blog.example' } } },
          headers: auth

      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(display_name: 'New name', note: 'New note', avatar_description: 'A cup of tea')
      expect(JSON.parse(user.fields)).to eq([{ 'name' => 'Blog', 'value' => 'https://blog.example' }])
      expect(user.avatar).to be_attached
      expect(response.parsed_body).to include('display_name' => 'New name', 'note' => 'New note',
                                              'avatar_description' => 'A cup of tea')
      expect(response.parsed_body['avatar']).to start_with('http')
      expect(response.parsed_body).not_to have_key('source')
    end

    it 'accepts PATCH with JSON as well' do
      patch '/api/v1/profile', params: { header_description: 'A tea field', locked: true }.to_json,
                               headers: auth.merge('Content-Type' => 'application/json')

      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(header_description: 'A tea field', manually_approves_followers: true)
      expect(response.parsed_body).to include('header_description' => 'A tea field', 'locked' => true)
    end

    it 'clears a description sent as an empty text or as null' do
      user.update!(avatar_description: 'A cup of tea', header_description: 'A tea field')

      put '/api/v1/profile', params: { avatar_description: '' }, headers: auth
      patch '/api/v1/profile', params: { header_description: nil }.to_json,
                               headers: auth.merge('Content-Type' => 'application/json')

      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(avatar_description: '', header_description: '')
    end

    # 公式のAndroidアプリ(とそれを取り込んだMoshidon)の「タブの設定」は、この3つだけを PUT で送る
    it 'saves the profile tab settings, and shows them in the account and to other servers', :memory_cache do
      expect do
        put '/api/v1/profile', params: { show_media: false, show_media_replies: false, show_featured: true }.to_json,
                               headers: auth.merge('Content-Type' => 'application/json')
      end.to have_enqueued_job(SendProfileUpdateJob).with(user.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('show_media' => false, 'show_media_replies' => false, 'show_featured' => true)

      get '/api/v1/accounts/verify_credentials', headers: auth
      expect(response.parsed_body).to include('show_media' => false, 'show_media_replies' => false, 'show_featured' => true)

      get "/users/#{user.username}", headers: { 'Accept' => 'application/activity+json' }
      expect(JSON.parse(response.body)).to include('showMedia' => false, 'showRepliesInMedia' => false, 'showFeatured' => true) # rubocop:disable Rails/ResponseParsedBody
    end

    it 'saves the domains of the sites that may name the account as the author' do
      patch '/api/v1/profile', params: { attribution_domains: ['https://Articles.example/', '*.notes.example'] }.to_json,
                               headers: auth.merge('Content-Type' => 'application/json')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['attribution_domains']).to eq(['articles.example', 'notes.example'])
    end

    it 'keeps hiding of the follow lists at its default, as this server does not have it' do
      patch '/api/v1/profile', params: { hide_collections: true }.to_json,
                               headers: auth.merge('Content-Type' => 'application/json')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('hide_collections' => false)
    end

    it 'does not change a tab setting sent as null' do
      user.update!(show_media: false)

      patch '/api/v1/profile', params: { show_media: nil }.to_json, headers: auth.merge('Content-Type' => 'application/json')

      expect(response).to have_http_status(:ok)
      expect(user.reload.show_media).to be(false)
    end

    it 'does not change the posting defaults, which belong to update_credentials' do
      patch '/api/v1/profile', params: { source: { privacy: 'private' } }, headers: auth

      expect(response).to have_http_status(:ok)
      expect(user.reload.setting('posting:default:visibility')).to eq('public')
    end

    it 'refuses a description over the limit, in the same form as Mastodon' do
      patch '/api/v1/profile', params: { display_name: 'New name', avatar_description: 'a' * 301 }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to start_with('Validation failed: Avatar description')
      expect(response.parsed_body['details']['avatar_description'].first).to include('error' => 'ERR_TOO_LONG')
      expect(user.reload).to have_attributes(display_name: 'Owner', avatar_description: '')
    end

    it 'refuses an image over the size limit, in the same form as Mastodon' do
      stub_const('FileUploadHandler::PROFILE_IMAGE_SIZE_LIMITS', { avatar: 1.kilobyte, header: 1.kilobyte })

      put '/api/v1/profile', params: { display_name: 'New name', avatar: png }, headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to start_with('Validation failed: Avatar must be smaller than')
      expect(response.parsed_body['details']['avatar'].first).to include('error' => 'ERR_LESS_THAN')
      expect(user.reload.display_name).to eq('Owner')
      expect(user.avatar).not_to be_attached
    end

    it 'accepts a description of exactly the limit told to clients' do
      get '/api/v2/instance'
      limit = response.parsed_body.dig('configuration', 'accounts', 'max_avatar_description_length')

      patch '/api/v1/profile', params: { avatar_description: 'a' * limit }, headers: auth

      expect(limit).to eq(300)
      expect(response).to have_http_status(:ok)
    end

    it 'needs a token that can write' do
      patch '/api/v1/profile', params: { display_name: 'New name' }, headers: bearer_headers_for(user, scopes: 'read')

      expect(response).to have_http_status(:forbidden)
      expect(user.reload.display_name).to eq('Owner')
    end
  end

  describe 'removing the images' do
    before { attach_images }

    it 'removes the avatar and returns the account, as verify_credentials does' do
      delete '/api/v1/profile/avatar', headers: auth

      expect(response).to have_http_status(:ok)
      expect(user.reload.avatar).not_to be_attached
      expect(user.header).to be_attached
      expect(response.parsed_body).to include('id' => user.id.to_s, 'username' => 'owner')
      expect(response.parsed_body).to have_key('source')

      get '/api/v1/profile', headers: auth
      expect(response.parsed_body['avatar']).to be_nil
      expect(response.parsed_body['header']).to be_present
    end

    it 'removes the header' do
      delete '/api/v1/profile/header', headers: auth

      expect(response).to have_http_status(:ok)
      expect(user.reload.header).not_to be_attached
      expect(user.avatar).to be_attached
    end

    it 'succeeds when there is no image to remove' do
      user.avatar.purge

      delete '/api/v1/profile/avatar', headers: auth

      expect(response).to have_http_status(:ok)
    end

    it 'needs a token that can write' do
      delete '/api/v1/profile/avatar', headers: bearer_headers_for(user, scopes: 'read')

      expect(response).to have_http_status(:forbidden)
      expect(user.reload.avatar).to be_attached
    end
  end

  describe 'telling other servers' do
    let(:deliveries) { [] }
    let(:follower) do
      create(:actor, :remote, domain: 'follower.example', ap_id: 'https://follower.example/users/reader',
                              inbox_url: 'https://follower.example/users/reader/inbox')
    end

    before do
      attach_images
      create(:follow, actor: follower, target_actor: user, accepted: true)
      sender = instance_double(ActivitySender)
      allow(ActivitySender).to receive(:new).and_return(sender)
      allow(sender).to receive(:send_activity) do |**delivery|
        deliveries << delivery
        { success: true, code: 202 }
      end
    end

    # フォロワーのサーバへ最後に送ったUpdateに入っている、アカウントの文書
    def sent_actor
      delivery = deliveries.last
      expect(delivery).to include(target_inbox: 'https://follower.example/users/reader/inbox')
      expect(delivery[:activity]).to include('type' => 'Update', 'actor' => user.ap_id)
      delivery[:activity]['object']
    end

    it 'sends the new descriptions as the summary of the icon and the image', :memory_cache do
      expect { patch '/api/v1/profile', params: { avatar_description: 'A cup of tea', header_description: 'A tea field' }, headers: auth }
        .to have_enqueued_job(SendProfileUpdateJob).with(user.id)
      perform_enqueued_jobs(only: SendProfileUpdateJob)

      expect(sent_actor['icon']).to include('type' => 'Image', 'summary' => 'A cup of tea')
      expect(sent_actor['image']).to include('type' => 'Image', 'summary' => 'A tea field')
    end

    it 'sends the description set through update_credentials' do
      patch '/api/v1/accounts/update_credentials', params: { avatar_description: 'A cup of tea' }, headers: auth
      perform_enqueued_jobs(only: SendProfileUpdateJob)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('avatar_description' => 'A cup of tea')
      expect(sent_actor['icon']['summary']).to eq('A cup of tea')
    end

    it 'sends an Update without the header after it is removed' do
      user.update_columns(header_description: 'A tea field')

      expect { delete '/api/v1/profile/header', headers: auth }.to have_enqueued_job(SendProfileUpdateJob).with(user.id)
      perform_enqueued_jobs(only: SendProfileUpdateJob)

      expect(sent_actor).not_to have_key('image')
      expect(sent_actor['icon']['url']).to be_present
    end

    it 'sends a new avatar that replaces the old one' do
      old_url = user.avatar_url

      put '/api/v1/profile', params: { avatar: png }, headers: auth
      perform_enqueued_jobs(only: SendProfileUpdateJob)

      expect(sent_actor['icon']['url']).to be_present
      expect(sent_actor['icon']['url']).not_to eq(old_url)
    end
  end

  # 他サーバのアカウントのタブの設定は、アカウントの文書の showMedia などから読む。文書に無い項目は今の値のまま
  # (MastodonのActivityPub::ProcessAccountServiceと同じ)
  describe 'the tab settings of an account on another server' do
    let(:uri) { 'https://tea.example/users/mio' }
    let!(:account) do
      create(:actor, :remote, ap_id: uri, username: 'mio', domain: 'tea.example', inbox_url: "#{uri}/inbox")
    end

    before do
      allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
      allow(ActivityPubHttpClient).to receive_messages(fetch_object: nil, fetch_verified: nil)
    end

    def deliver_profile(extra)
      document = { 'id' => uri, 'type' => 'Person', 'preferredUsername' => 'mio', 'inbox' => "#{uri}/inbox",
                   'outbox' => "#{uri}/outbox",
                   'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => account.public_key } }
      activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{uri}#updates/#{SecureRandom.hex(4)}",
                   'type' => 'Update', 'actor' => uri, 'object' => document.merge(extra) }
      headers = { 'Content-Type' => 'application/activity+json',
                  'Signature' => %(keyId="#{uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
      post '/inbox', params: activity.to_json, headers: headers
      expect(response).to have_http_status(:accepted)
    end

    def tab_settings
      get "/api/v1/accounts/#{account.id}", headers: auth
      expect(response).to have_http_status(:ok)
      response.parsed_body.slice('show_media', 'show_media_replies', 'show_featured')
    end

    it 'shows what the profile says, and keeps the settings it does not mention' do
      deliver_profile('showMedia' => false, 'showFeatured' => false)
      expect(tab_settings).to eq('show_media' => false, 'show_media_replies' => true, 'show_featured' => false)

      deliver_profile('showFeatured' => true)
      expect(tab_settings).to eq('show_media' => false, 'show_media_replies' => true, 'show_featured' => true)
    end
  end
end
