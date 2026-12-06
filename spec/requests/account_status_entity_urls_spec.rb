# frozen_string_literal: true

require 'rails_helper'
require 'vips'

# アカウント・投稿・添付・カードのURLと種類をMastodonにそろえる
RSpec.describe 'URLs and types in account and status entities', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:base_url) { Rails.application.config.activitypub.base_url }

  def remote_actor(raw_data)
    create(:actor, :remote, domain: 'social.example', ap_id: 'https://social.example/users/kumo',
                            inbox_url: 'https://social.example/users/kumo/inbox', raw_data: raw_data.to_json)
  end

  describe 'account url' do
    it 'is the profile page from the actor document' do
      account = remote_actor('url' => 'https://social.example/@kumo')

      get "/api/v1/accounts/#{account.id}", headers: auth

      expect(response.parsed_body).to include('url' => 'https://social.example/@kumo', 'uri' => 'https://social.example/users/kumo')
    end

    it 'takes the HTML page out of a list of links' do
      account = remote_actor('url' => [{ 'type' => 'Link', 'mediaType' => 'application/activity+json', 'href' => 'https://social.example/ap/kumo' },
                                       { 'type' => 'Link', 'mediaType' => 'text/html', 'href' => 'https://social.example/profile/kumo' }])

      get "/api/v1/accounts/#{account.id}", headers: auth

      expect(response.parsed_body['url']).to eq('https://social.example/profile/kumo')
    end

    it 'is the ap_id when the page is on another host' do
      account = remote_actor('url' => 'https://elsewhere.example/@kumo')

      get "/api/v1/accounts/#{account.id}", headers: auth

      expect(response.parsed_body['url']).to eq('https://social.example/users/kumo')
    end
  end

  describe 'status url' do
    let(:author) { remote_actor({}) }

    it 'is the page of a remote status' do
      status = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://social.example/users/kumo/statuses/1',
                                                     url: 'https://social.example/@kumo/1')

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body).to include('url' => 'https://social.example/@kumo/1', 'uri' => 'https://social.example/users/kumo/statuses/1')
    end

    it 'is the ap_id when the stored url is not a URL' do
      status = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://social.example/users/kumo/statuses/2',
                                                     url: '["https://social.example/@kumo/2"]')

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['url']).to eq('https://social.example/users/kumo/statuses/2')
    end
  end

  describe 'default images' do
    it 'returns absolute URLs and serves the empty header image' do
      get "/api/v1/accounts/#{user.id}", headers: auth

      expect(response.parsed_body).to include('header' => "#{base_url}/headers/original/missing.png",
                                              'header_static' => "#{base_url}/headers/original/missing.png")
      expect(response.parsed_body['avatar']).to start_with("#{base_url}/")

      get '/headers/original/missing.png'

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('image/png')
      image = Vips::Image.new_from_buffer(response.body, '')
      expect([image.width, image.height, image.bands]).to eq([1, 1, 4])
      expect(image.extract_band(3).max).to eq(0)
    end
  end

  describe 'preview of remote media that is not downloaded yet' do
    let(:author) { remote_actor({}) }
    let(:status) { create(:activity_pub_object, :remote, actor: author) }

    it 'has no preview for a video without a thumbnail' do
      video = create(:media_attachment, :video, actor: author, object: status, remote_url: 'https://files.social.example/clip.mp4')

      get "/api/v1/statuses/#{status.id}", headers: auth

      attachment = response.parsed_body['media_attachments'].first
      expect(attachment['url']).to end_with("/media_proxy/#{video.id}")
      expect(attachment['preview_url']).to be_nil
    end

    it 'keeps the proxied preview for an image' do
      image = create(:media_attachment, actor: author, object: status, remote_url: 'https://files.social.example/a.jpg')

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['media_attachments'].first['preview_url']).to end_with("/media_proxy/#{image.id}/small")
    end

    it 'does not send the small proxy of a video to the video file' do
      video = create(:media_attachment, :video, actor: author, object: status, remote_url: 'https://files.social.example/clip.mp4')

      get "/media_proxy/#{video.id}/small"

      expect(response).to have_http_status(:not_found)
      expect(RemoteMediaDownloadJob).to have_been_enqueued.with(video.id)
    end
  end

  describe 'card' do
    let(:url) { 'https://news.example/articles/tea' }

    before { LinkPreview.create!(url: url, title: 'Tea', description: 'About tea', preview_type: 'article') }

    it 'is always a link card' do
      status = create(:activity_pub_object, actor: user, content: %(<p><a href="#{url}">#{url}</a></p>))

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['card']).to include('url' => url, 'type' => 'link')
    end

    it 'is not added to a status that quotes another' do
      quoted = create(:activity_pub_object, actor: user)
      status = create(:activity_pub_object, actor: user, content: %(<p><a href="#{url}">#{url}</a></p>))
      QuotePost.create!(actor: user, object: status, quoted_object: quoted, visibility: 'public', ap_id: "#{status.ap_id}#quote")

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['card']).to be_nil
      expect(response.parsed_body['quote']).to be_present
    end
  end
end
