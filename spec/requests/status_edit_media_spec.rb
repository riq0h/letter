# frozen_string_literal: true

require 'rails_helper'

# 投稿の編集での添付の扱い(MastodonのUpdateStatusServiceと同じ)
RSpec.describe 'Editing a status with media', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:status) { create(:activity_pub_object, actor: owner, local: true, visibility: 'public', content: 'Photos') }
  let!(:first) { create(:media_attachment, actor: owner, object: status, description: 'first') }
  let!(:second) { create(:media_attachment, actor: owner, object: status, description: 'second') }

  def edit(params)
    put "/api/v1/statuses/#{status.id}", params: { status: 'Photos, edited' }.merge(params), headers: headers
  end

  def media_ids_in(json)
    json['media_attachments'].pluck('id')
  end

  it 'keeps the record of an attachment removed by the edit and shows it in the history' do
    edit(media_ids: [second.id])

    expect(response).to have_http_status(:ok)
    expect(media_ids_in(response.parsed_body)).to eq([second.id.to_s])
    expect(MediaAttachment.exists?(first.id)).to be(true)

    get "/api/v1/statuses/#{status.id}/history", headers: headers
    versions = response.parsed_body
    expect(media_ids_in(versions.first)).to eq([first.id.to_s, second.id.to_s])
    expect(media_ids_in(versions.last)).to eq([second.id.to_s])
  end

  it 'does not send the removed attachment to other servers' do
    edit(media_ids: [second.id])

    names = status.reload.to_activitypub['attachment'].pluck('name')
    expect(names).to eq(['second'])
  end

  it 'keeps the attachments in the history when all of them are removed' do
    edit(media_ids: [])

    expect(response.parsed_body['media_attachments']).to eq([])
    expect(status.reload.ordered_media_attachments).to be_empty
    expect(MediaAttachment.where(id: [first.id, second.id]).pluck(:object_id)).to eq([status.id, status.id])

    get "/api/v1/statuses/#{status.id}/history", headers: headers
    expect(media_ids_in(response.parsed_body.first)).to eq([first.id.to_s, second.id.to_s])
  end

  it 'shows the attachments in the order of media_ids' do
    added = create(:media_attachment, actor: owner, description: 'added')

    edit(media_ids: [second.id, added.id, first.id])

    expect(media_ids_in(response.parsed_body)).to eq([second.id, added.id, first.id].map(&:to_s))
    get "/api/v1/statuses/#{status.id}", headers: headers
    expect(media_ids_in(response.parsed_body)).to eq([second.id, added.id, first.id].map(&:to_s))
  end

  it 'changes the description and focus sent in media_attributes' do
    edit(media_ids: [first.id, second.id],
         media_attributes: [{ id: first.id, description: 'A cat on a sofa', focus: '0.5,-0.25' }])

    expect(response).to have_http_status(:ok)
    edited = response.parsed_body['media_attachments'].first
    expect(edited['description']).to eq('A cat on a sofa')
    expect(edited.dig('meta', 'focus')).to eq('x' => 0.5, 'y' => -0.25)
    expect(status.reload.to_activitypub['attachment'].first['name']).to eq('A cat on a sofa')
  end

  it 'shows the description of that time in the history' do
    edit(media_ids: [first.id, second.id], media_attributes: [{ id: first.id, description: 'new text' }])

    get "/api/v1/statuses/#{status.id}/history", headers: headers
    versions = response.parsed_body
    expect(versions.first['media_attachments'].first['description']).to eq('first')
    expect(versions.last['media_attachments'].first['description']).to eq('new text')
  end

  it 'refuses media that belongs to another status and changes nothing' do
    other_status = create(:activity_pub_object, actor: owner, local: true, content: 'Other')
    foreign = create(:media_attachment, actor: owner, object: other_status)

    expect { edit(media_ids: [first.id, foreign.id]) }.not_to change(StatusEdit, :count)

    expect(response).to have_http_status(:unprocessable_content)
    expect(status.reload.content).not_to include('edited')
    expect(foreign.reload.object_id).to eq(other_status.id)
  end

  describe 'posting' do
    it 'shows the attachments in the order of media_ids' do
      one = create(:media_attachment, actor: owner)
      two = create(:media_attachment, actor: owner)

      post '/api/v1/statuses', params: { status: 'New', media_ids: [two.id, one.id] }, headers: headers

      expect(response).to have_http_status(:created)
      expect(media_ids_in(response.parsed_body)).to eq([two.id.to_s, one.id.to_s])
    end
  end

  describe 'a failed edit' do
    it 'leaves no history entry and sends nothing when the text is too long' do
      expect do
        edit(status: 'a' * 10_001, media_ids: [second.id])
      end.not_to have_enqueued_job(SendActivityJob)

      expect(response).to have_http_status(:unprocessable_content)
      expect(StatusEdit.where(object_id: status.id)).to be_empty
      expect(status.reload.ordered_media_attachments).to eq([first, second])
      expect(Activity.where(object_ap_id: status.ap_id, activity_type: 'Update')).to be_empty
    end
  end

  describe 'the media tab of the account' do
    it 'leaves out a status whose attachments were all removed' do
      edit(media_ids: [])

      get "/api/v1/accounts/#{owner.id}/statuses", params: { only_media: true }, headers: headers

      expect(response.parsed_body.pluck('id')).not_to include(status.id.to_s)
    end
  end
end
