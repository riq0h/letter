# frozen_string_literal: true

require 'rails_helper'

# ActivityPub用のURL(/users/...)は、HTMLを求めるリクエストをHTMLのページへ転送する。
# 判定はAcceptヘッダで行い、User-Agentでは決めない
RSpec.describe 'ActivityPub URLs requested as HTML', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:post_record) { create(:activity_pub_object, actor: owner, local: true) }
  let(:preview_fetcher) do
    { 'Accept' => 'text/html', 'User-Agent' => 'Mastodon/5.0.0 (http.rb/5.2.0; +https://social.example/) Bot' }
  end

  it 'redirects a link preview fetch of a post to its page, though the fetcher is a fediverse server' do
    get "/users/#{owner.username}/posts/#{post_record.id}", headers: preview_fetcher

    expect(response).to have_http_status(:moved_permanently)
    expect(response).to redirect_to("/@#{owner.username}/#{post_record.id}")
  end

  it 'redirects a link preview fetch of an account to its profile page' do
    get "/users/#{owner.username}", headers: preview_fetcher

    expect(response).to have_http_status(:moved_permanently)
    expect(response).to redirect_to("/@#{owner.username}")
  end

  it 'serves the ActivityPub document when it is asked for' do
    get "/users/#{owner.username}/posts/#{post_record.id}",
        headers: { 'Accept' => 'application/activity+json', 'User-Agent' => 'Mozilla/5.0' }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/activity+json')
  end

  it 'serves the ActivityPub document when the request does not say what it wants' do
    get "/users/#{owner.username}", headers: { 'Accept' => '*/*', 'User-Agent' => 'curl/8.0' }

    expect(response).to have_http_status(:ok)
    expect(ActiveSupport::JSON.decode(response.body)['type']).to eq('Person')
  end

  it 'routes the ActivityPub URLs to the ActivityPub controllers' do
    expect(Rails.application.routes.recognize_path('/users/owner/posts/1')).to include(controller: 'objects', action: 'show')
    expect(Rails.application.routes.recognize_path('/users/owner')).to include(controller: 'actors', action: 'show')
  end
end
