# frozen_string_literal: true

require 'rails_helper'

# 注意書き(CW)を付けた自分の投稿は、閲覧注意(sensitive)にする(MastodonのPostStatusService・UpdateStatusServiceと同じ)。
# 他サーバの投稿は、受け取った値のまま
RSpec.describe 'Posts with a content warning', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  def create_status(params = {})
    post '/api/v1/statuses', params: { status: 'Hello' }.merge(params), headers: auth
    ActivityPubObject.find(response.parsed_body['id'])
  end

  def edit_status(status, params)
    put "/api/v1/statuses/#{status.id}", params: { status: 'Edited' }.merge(params), headers: auth
    expect(response).to have_http_status(:ok)
    status.reload
  end

  it 'marks a new post with a content warning as sensitive' do
    status = create_status(spoiler_text: 'Spoilers', sensitive: false)

    expect(status.sensitive).to be(true)
    expect(response.parsed_body['sensitive']).to be(true)
  end

  it 'leaves a new post without a content warning as the client chose' do
    expect(create_status(sensitive: false).sensitive).to be(false)
  end

  it 'marks a post as sensitive when an edit adds a content warning' do
    status = create_status

    expect(edit_status(status, spoiler_text: 'Spoilers', sensitive: false).sensitive).to be(true)
  end

  it 'lets an edit that removes the content warning turn the flag off' do
    status = create_status(spoiler_text: 'Spoilers')

    expect(edit_status(status, spoiler_text: '', sensitive: false).sensitive).to be(false)
  end

  it 'marks a scheduled post with a content warning as sensitive' do
    scheduled = create(:scheduled_status, actor: owner,
                                          params: { 'status' => 'Later', 'spoiler_text' => 'Spoilers', 'sensitive' => false })

    expect(PublishScheduledStatusOrganizer.call(scheduled).status.sensitive).to be(true)
  end

  it 'keeps the flag of a post from another server as received' do
    remote = create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice')
    create(:follow, :accepted, actor: owner, target_actor: remote)
    activity = { 'type' => 'Create', 'actor' => remote.ap_id,
                 'object' => { 'id' => 'https://remote.example/notes/1', 'type' => 'Note', 'attributedTo' => remote.ap_id,
                               'content' => '<p>Hello</p>', 'summary' => 'Spoilers', 'sensitive' => false,
                               'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                               'published' => Time.current.iso8601 } }

    expect(CreateActivityOrganizer.call(activity, remote).object.sensitive).to be(false)
  end
end
