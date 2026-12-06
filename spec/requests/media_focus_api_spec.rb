# frozen_string_literal: true

require 'rails_helper'

# アップロードと更新で、注目点(focus "x,y")を受け取る(Mastodonの Api::V1::MediaController と同じ)。
# 投稿に載せると、他サーバへは focalPoint として送る
RSpec.describe 'Focus of uploaded media', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:image) { fixture_file_upload(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png') }

  def focus_in(json)
    json.dig('meta', 'focus')
  end

  it 'keeps the focus sent with an upload to /api/v2/media' do
    post '/api/v2/media', params: { file: image, description: 'A cat', focus: '0.25,-0.5' }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(focus_in(response.parsed_body)).to eq('x' => 0.25, 'y' => -0.5)
    expect(response.parsed_body['description']).to eq('A cat')
  end

  it 'keeps the focus sent with an upload to /api/v1/media' do
    post '/api/v1/media', params: { file: image, focus: '-0.75,0.1' }, headers: headers

    expect(response).to have_http_status(:created)
    expect(focus_in(response.parsed_body)).to eq('x' => -0.75, 'y' => 0.1)
  end

  it 'uploads without a focus when none is sent' do
    post '/api/v2/media', params: { file: image }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(focus_in(response.parsed_body)).to be_nil
  end

  it 'changes the focus with PUT /api/v1/media/:id and keeps the description' do
    media = create(:media_attachment, actor: owner, description: 'A cat')

    put "/api/v1/media/#{media.id}", params: { focus: '-1.0,1.0' }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(focus_in(response.parsed_body)).to eq('x' => -1.0, 'y' => 1.0)
    expect(media.reload.description).to eq('A cat')
  end

  it 'keeps the focus when the value cannot be read' do
    media = create(:media_attachment, actor: owner, metadata: { focus_x: 0.5, focus_y: 0.5 }.to_json)

    put "/api/v1/media/#{media.id}", params: { focus: 'center', description: 'A dog' }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(focus_in(response.parsed_body)).to eq('x' => 0.5, 'y' => 0.5)
    expect(response.parsed_body['description']).to eq('A dog')
  end

  it 'sends the focus of the upload to other servers as focalPoint' do
    post '/api/v2/media', params: { file: image, focus: '0.25,-0.5' }, headers: headers
    media_id = response.parsed_body['id']

    post '/api/v1/statuses', params: { status: 'Look', media_ids: [media_id] }, headers: headers

    expect(response).to have_http_status(:created)
    status = ActivityPubObject.find(response.parsed_body['id'])
    expect(status.to_activitypub['attachment'].first['focalPoint']).to eq([0.25, -0.5])
  end
end
