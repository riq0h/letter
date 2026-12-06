# frozen_string_literal: true

require 'rails_helper'

# GET /api/v1/statuses/:id/quotes は、引用のIDでページングし、承認待ちの引用と、
# ブロック・ミュートしている相手の引用を出さない(Mastodonの Api::V1::Statuses::QuotesController と同じ)
RSpec.describe 'GET /api/v1/statuses/:id/quotes', type: :request do
  let(:user) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:status) { create(:activity_pub_object, actor: user) }

  def quote_by(actor, quoted = status)
    quoting = create(:activity_pub_object, :remote, actor: actor)
    QuotePost.create!(actor: actor, object: quoting, quoted_object: quoted, visibility: 'public', ap_id: "#{quoting.ap_id}#quote")
  end

  def link_params(rel)
    url = response.headers['Link'].to_s[/<([^>]+)>; rel="#{rel}"/, 1]
    url && Rack::Utils.parse_nested_query(URI(url).query)
  end

  it 'pages by the quote and links to the next page' do
    quotes = Array.new(3) { quote_by(create(:actor, :remote)) }

    get "/api/v1/statuses/#{status.id}/quotes", params: { limit: 2 }, headers: auth

    expect(response.parsed_body.pluck('id')).to eq([quotes[2].object.id, quotes[1].object.id])
    expect(link_params('next')).to eq('max_id' => quotes[1].id.to_s, 'limit' => '2')

    get "/api/v1/statuses/#{status.id}/quotes", params: link_params('next'), headers: auth

    expect(response.parsed_body.pluck('id')).to eq([quotes[0].object.id])
    expect(link_params('next')).to be_nil
  end

  it 'leaves out quotes by accounts the user blocks or mutes' do
    blocked = create(:actor, :remote)
    muted = create(:actor, :remote)
    create(:block, actor: user, target_actor: blocked)
    create(:mute, actor: user, target_actor: muted)
    quote_by(blocked)
    quote_by(muted)
    shown = quote_by(create(:actor, :remote))

    get "/api/v1/statuses/#{status.id}/quotes", headers: auth

    expect(response.parsed_body.pluck('id')).to eq([shown.object.id])
  end

  it 'leaves out quotes still waiting for the approval of the quoted author' do
    # 引用の許可設定を示す投稿の作者のサーバは、承認を返してくるまで引用を認めない
    policy = { 'canQuote' => { 'automaticApproval' => ['https://www.w3.org/ns/activitystreams#Public'] } }
    remote_status = create(:activity_pub_object, :remote, actor: create(:actor, :remote),
                                                          raw_data: { 'interactionPolicy' => policy }.to_json)
    own_quote = create(:activity_pub_object, actor: user)
    QuotePost.create!(actor: user, object: own_quote, quoted_object: remote_status, visibility: 'public',
                      ap_id: "#{own_quote.ap_id}#quote")

    get "/api/v1/statuses/#{remote_status.id}/quotes", headers: auth

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq([])
  end
end
