# frozen_string_literal: true

require 'rails_helper'

# このサーバのアカウントと投稿の url は、人が開くページ(/@名前・/@名前/<id>)で、id(/users/名前・ap_id)とは別
# (MastodonのActivityPub::TagManager#url_for と uri_for と同じ)。APIと、他サーバへ出す文書の両方で同じ
RSpec.describe 'URLs of local accounts and statuses', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:activitypub) { { 'Accept' => 'application/activity+json' } }

  # application/activity+json の応答は parsed_body では読めない
  def document
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  describe 'account' do
    it 'has the profile page as url and /users/<name> as uri in the API' do
      get "/api/v1/accounts/#{owner.id}", headers: auth

      expect(response.parsed_body).to include('url' => "#{base_url}/@owner", 'uri' => "#{base_url}/users/owner")
    end

    it 'has the profile page as url and /users/<name> as id in the actor document, whichever URL is fetched' do
      ["/users/#{owner.username}", "/@#{owner.username}"].each do |path|
        get path, headers: activitypub

        expect(response).to have_http_status(:ok)
        expect(document).to include('id' => "#{base_url}/users/owner", 'url' => "#{base_url}/@owner")
      end
    end

    it 'is the url of a mention of the account' do
      author = create(:actor, :remote, username: 'kumo', domain: 'social.example')
      status = create(:activity_pub_object, :remote, actor: author)
      Mention.create!(object: status, actor: owner, ap_id: "#{status.ap_id}#mention-owner")

      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body['mentions']).to contain_exactly(include('id' => owner.id.to_s, 'url' => "#{base_url}/@owner"))
    end
  end

  describe 'status' do
    let(:status) { create(:activity_pub_object, :note, actor: owner) }

    it 'has the status page as url and the ap_id as uri in the API' do
      get "/api/v1/statuses/#{status.id}", headers: auth

      expect(response.parsed_body).to include('url' => "#{base_url}/@owner/#{status.id}", 'uri' => status.ap_id)
    end

    it 'has the status page as url and the ap_id as id in the Note, whichever URL is fetched' do
      ["/users/owner/posts/#{status.id}", "/@owner/#{status.id}"].each do |path|
        get path, headers: activitypub

        expect(response).to have_http_status(:ok)
        expect(document).to include('type' => 'Note', 'id' => status.ap_id, 'url' => "#{base_url}/@owner/#{status.id}")
      end
    end
  end
end
