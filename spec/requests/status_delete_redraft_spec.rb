# frozen_string_literal: true

require 'rails_helper'

# 投稿を削除しても、添付は投稿から外すだけで残す(削除して下書きに戻すため。Mastodonと同じ)
RSpec.describe 'Deleting a status with media', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:status) { create(:activity_pub_object, actor: owner, local: true, visibility: 'public', content: '<p>A typo</p>') }
  let!(:media) { create(:media_attachment, actor: owner, object: status, updated_at: 1.month.ago) }

  it 'returns the attachments and the source text, and keeps the media unattached' do
    delete "/api/v1/statuses/#{status.id}", headers: headers

    expect(response).to have_http_status(:ok)
    json = response.parsed_body
    expect(json['media_attachments'].pluck('id')).to eq([media.id.to_s])
    expect(json['text']).to eq('A typo')
    expect(ActivityPubObject.exists?(status.id)).to be(false)
    expect(media.reload.object_id).to be_nil
    expect(media.updated_at).to be > 1.minute.ago
  end

  it 'keeps the media attached and reports the failure when the status cannot be destroyed' do
    allow_any_instance_of(ActivityPubObject).to receive(:destroy).and_return(false)

    delete "/api/v1/statuses/#{status.id}", headers: headers

    expect(response).to have_http_status(:unprocessable_content)
    expect(ActivityPubObject.exists?(status.id)).to be(true)
    expect(media.reload.object_id).to eq(status.id)
  end

  it 'lets the media be used again in a new status' do
    delete "/api/v1/statuses/#{status.id}", headers: headers

    post '/api/v1/statuses', params: { status: 'Fixed', media_ids: [media.id] }, headers: headers

    expect(response).to have_http_status(:created)
    expect(response.parsed_body['media_attachments'].pluck('id')).to eq([media.id.to_s])
  end

  it 'deletes the media as well when delete_media is set' do
    delete "/api/v1/statuses/#{status.id}", params: { delete_media: true }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(MediaAttachment.exists?(media.id)).to be(false)
  end
end
