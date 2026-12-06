# frozen_string_literal: true

require 'rails_helper'

# 投稿を直列化できなかったときも、偽の投稿(id '0'・作者の無い投稿)を返さず、本物のidと作者で返す。
# 同じidの投稿が並んだり作者の無い投稿が混ざったりすると、クライアントの表示やキャッシュが壊れる
RSpec.describe 'Statuses that fail to serialize', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) { create(:actor, :remote) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    allow_any_instance_of(ActivityPubObject).to receive(:public_url).and_raise(StandardError, 'broken')
  end

  it 'returns the real id and author of a status it cannot serialize' do
    status = create(:activity_pub_object, :note, actor: author, visibility: 'public')

    get "/api/v1/statuses/#{status.id}", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['id']).to eq(status.id.to_s)
    expect(response.parsed_body.dig('account', 'id')).to eq(author.id.to_s)
  end

  it 'keeps the statuses of a timeline apart when several of them cannot be serialized' do
    first = create(:activity_pub_object, :note, actor: owner, visibility: 'public')
    second = create(:activity_pub_object, :note, actor: owner, visibility: 'public')

    get '/api/v1/timelines/public', params: { local: true }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck('id')).to contain_exactly(first.id.to_s, second.id.to_s)
    expect(response.parsed_body.map { |status| status.dig('account', 'id') }.uniq).to eq([owner.id.to_s])
  end
end
