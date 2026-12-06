# frozen_string_literal: true

require 'rails_helper'

# 編集のための元の文(GET /api/v1/statuses/:id/source の text)と、削除の応答の text では、
# 他サーバの相手へのメンションを @username@domain の形で返す(Mastodonの source と同じ)。
# クライアントはこの文を直して送り直すので、domain が落ちるとメンションが外れる
RSpec.describe 'The source text of a status', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let!(:alice) do
    create(:actor, :remote, username: 'alice', domain: 'far.example', ap_id: 'https://far.example/users/alice',
                            inbox_url: 'https://far.example/users/alice/inbox')
  end

  def create_status(text)
    post '/api/v1/statuses', params: { status: text }, headers: auth
    expect(response).to have_http_status(:created)
    ActivityPubObject.find(response.parsed_body['id'])
  end

  def source_text(status)
    get "/api/v1/statuses/#{status.id}/source", headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body['text']
  end

  it 'gives back the text as written, with the domain of a mention of another server' do
    text = "Hello @alice@far.example and @owner #tea\nhttps://example.com/page?a=1&b=2"
    status = create_status(text)

    expect(source_text(status)).to eq(text)
  end

  it 'keeps the mention when the source text is saved again as an edit' do
    status = create_status('Hello @alice@far.example')

    put "/api/v1/statuses/#{status.id}", params: { status: source_text(status) }, headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['mentions'].pluck('acct')).to eq(['alice@far.example'])
    expect(status.reload.content).to include(%(href="#{alice.ap_id}"))
    expect(status.mentioned_actors).to eq([alice])
  end

  it 'gives the source text in the response of a deletion' do
    status = create_status('Bye @alice@far.example')

    delete "/api/v1/statuses/#{status.id}", headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['text']).to eq('Bye @alice@far.example')
  end
end
