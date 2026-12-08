# frozen_string_literal: true

require 'rails_helper'

# ブーストの公開範囲(POST /api/v1/statuses/:id/reblog の visibility)。Mastodonと同じく、選んだ公開範囲で
# Announceの宛先を決め、フォロワー限定のブーストは公開のページなどに出さない。
# 指定が無ければ投稿の既定の公開範囲、フォロワー限定の投稿のブーストは元の投稿の公開範囲
RSpec.describe 'Visibility of a boost', type: :request do
  let(:public_collection) { 'https://www.w3.org/ns/activitystreams#Public' }
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:author) do
    create(:actor, :remote, username: 'kaede', domain: 'author.example', inbox_url: 'https://author.example/users/kaede/inbox')
  end
  let(:follower_inbox) { 'https://followers.example/inbox' }
  let(:sent) { [] }

  before do
    follower = create(:actor, :remote, domain: 'followers.example', inbox_url: 'https://followers.example/users/mio/inbox',
                                       shared_inbox_url: follower_inbox)
    create(:follow, :accepted, actor: follower, target_actor: owner)
    allow(SendActivityJob).to receive(:perform_later) do |activity_id, inboxes|
      data = SendActivityJob.new.send(:build_activity_data, Activity.find(activity_id))
      sent << { data: JSON.parse(data.to_json), inboxes: inboxes }
    end
  end

  def remote_post(content, visibility: 'public')
    create(:activity_pub_object, :note, :remote, actor: author, visibility: visibility, content: "<p>#{content}</p>")
  end

  def boost(status, **params)
    post "/api/v1/statuses/#{status.id}/reblog", params: params, headers: auth
  end

  def sent_of(type)
    sent.select { |delivery| delivery[:data]['type'] == type }
  end

  it 'addresses an unlisted boost and its undo to the followers, with Public in cc' do
    status = remote_post('Quiet boost')

    boost(status, visibility: 'unlisted')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['visibility']).to eq('unlisted')
    announce = sent_of('Announce').sole
    expect(announce[:data]['to']).to eq([owner.followers_url])
    expect(announce[:data]['cc']).to contain_exactly(public_collection, author.ap_id)
    expect(announce[:inboxes]).to contain_exactly(author.inbox_url, follower_inbox)

    post "/api/v1/statuses/#{status.id}/unreblog", headers: auth

    undo = sent_of('Undo').sole
    expect(undo[:data]['to']).to eq([owner.followers_url])
    expect(undo[:data]['object']).to include('id' => announce[:data]['id'], 'to' => [owner.followers_url],
                                             'cc' => announce[:data]['cc'])
    expect(undo[:inboxes]).to match_array(announce[:inboxes])

    get "/activities/#{Activity.find_by!(activity_type: 'Undo', target_ap_id: announce[:data]['id']).id}",
        headers: { 'Accept' => 'application/activity+json' }
    expect(response).to have_http_status(:ok)
  end

  it 'addresses a followers-only boost to the followers only' do
    boost(remote_post('Boost for followers'), visibility: 'private')

    expect(response.parsed_body['visibility']).to eq('private')
    announce = sent_of('Announce').sole
    expect(announce[:data]['to']).to eq([owner.followers_url])
    expect(announce[:data]['cc']).to eq([author.ap_id])
    expect(announce[:inboxes]).to contain_exactly(author.inbox_url, follower_inbox)
  end

  it 'keeps a followers-only boost and its undo off the public pages and the public APIs, but shows it to the owner' do
    shown = remote_post('Boosted for everyone')
    hidden = remote_post('Boosted for followers')
    boost(shown)
    boost(hidden, visibility: 'private')
    private_boost = Reblog.find_by!(object: hidden)

    get "/@#{owner.username}"
    expect(response.body).to include('Boosted for everyone')
    expect(response.body).not_to include('Boosted for followers')

    get root_path
    expect(response.body).to include('Boosted for everyone')
    expect(response.body).not_to include('Boosted for followers')

    get "/api/v1/accounts/#{owner.id}/statuses"
    expect(response.parsed_body.pluck('id')).to eq([Reblog.find_by!(object: shown).timeline_id])

    get "/api/v1/statuses/#{hidden.id}/reblogged_by"
    expect(response.parsed_body).to eq([])

    get "/activities/#{Activity.find_by!(activity_type: 'Announce', target_ap_id: hidden.ap_id).id}",
        headers: { 'Accept' => 'application/activity+json' }
    expect(response).to have_http_status(:not_found)

    get "/api/v1/accounts/#{owner.id}/statuses", headers: auth
    expect(response.parsed_body.pluck('id')).to include(private_boost.timeline_id)

    post "/api/v1/statuses/#{hidden.id}/unreblog", headers: auth
    get "/activities/#{Activity.find_by!(activity_type: 'Undo').id}", headers: { 'Accept' => 'application/activity+json' }
    expect(response).to have_http_status(:not_found)
  end

  it 'treats a boost recorded without a visibility as public everywhere' do
    status = remote_post('Boost without a recorded visibility')
    boost(status)
    Reblog.find_by!(object: status).update_column(:visibility, nil)

    get "/@#{owner.username}"
    expect(response.body).to include('Boost without a recorded visibility')

    get "/api/v1/accounts/#{owner.id}/statuses"
    expect(response.parsed_body.sole).to include('visibility' => 'public')

    get "/api/v1/statuses/#{status.id}/reblogged_by"
    expect(response.parsed_body.pluck('id')).to eq([owner.id.to_s])

    get "/activities/#{Activity.find_by!(activity_type: 'Announce').id}", headers: { 'Accept' => 'application/activity+json' }
    expect(JSON.parse(response.body)['to']).to eq([public_collection]) # rubocop:disable Rails/ResponseParsedBody
  end

  it 'uses the default visibility for new posts when none is given' do
    owner.update_setting('posting:default:visibility', 'unlisted')

    boost(remote_post('Boost without a choice'))

    expect(response.parsed_body['visibility']).to eq('unlisted')
    expect(sent_of('Announce').sole[:data]['to']).to eq([owner.followers_url])
  end

  it 'boosts publicly when nothing is chosen and the default is public' do
    boost(remote_post('Boost by default'))

    expect(response.parsed_body['visibility']).to eq('public')
    expect(sent_of('Announce').sole[:data]['to']).to eq([public_collection])
  end

  it 'keeps a boost of our own followers-only post followers-only, whatever was chosen' do
    own_post = create(:activity_pub_object, :note, actor: owner, visibility: 'private')

    boost(own_post, visibility: 'public')

    expect(response.parsed_body['visibility']).to eq('private')
    expect(sent_of('Announce').sole[:data]['to']).to eq([owner.followers_url])
  end

  it 'refuses a visibility a boost cannot have with 422, and sends nothing' do
    status = remote_post('Boost as a direct message')

    expect { boost(status, visibility: 'direct') }.not_to change(Reblog, :count)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body['error']).to start_with('Validation failed')
    expect(sent).to be_empty
  end
end
