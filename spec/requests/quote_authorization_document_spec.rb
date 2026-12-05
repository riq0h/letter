# frozen_string_literal: true

require 'rails_helper'

# 引用の承認の証明(QuoteAuthorization)の文書。ブラウザで開いても同じ文書を返す
# (MastodonのActivityPub::QuoteAuthorizationsControllerと同じ)
RSpec.describe 'Quote authorization documents', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:quoter) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:authorization) do
    quoted = create(:activity_pub_object, actor: owner)
    quoting = create(:activity_pub_object, :remote, actor: quoter, ap_id: 'https://remote.example/notes/1')
    quote_post = QuotePost.record!(quoting, quoted)
    quote_post.create_self_authorization!
    quote_post.reload.quote_authorization
  end

  # activity+json の応答は parsed_body では読まれないので、明示的に読む
  def body
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  it 'returns the document to a server that fetches it' do
    get URI(authorization.ap_id).path, headers: { 'Accept' => 'application/activity+json' }

    expect(response).to have_http_status(:ok)
    expect(body).to include('type' => 'QuoteAuthorization', 'interactingObject' => 'https://remote.example/notes/1')
  end

  it 'returns the same document when it is opened in a browser' do
    get URI(authorization.ap_id).path, headers: { 'Accept' => 'text/html' }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/activity+json')
    expect(body).to include('id' => authorization.ap_id, 'type' => 'QuoteAuthorization')
  end

  it 'answers 404 for an unknown authorization' do
    get '/quote_auth/unknown', headers: { 'Accept' => 'text/html' }

    expect(response).to have_http_status(:not_found)
  end
end
