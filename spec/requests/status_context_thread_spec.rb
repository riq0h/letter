# frozen_string_literal: true

require 'rails_helper'

# スレッドの文脈(context)の件数・並び・見せない投稿(MastodonのApi::V1::Statuses::ContextsControllerと同じ)
RSpec.describe 'GET /api/v1/statuses/:id/context', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:author) { create(:actor, :remote) }

  def post_by(actor, reply_to: nil, visibility: 'public')
    create(:activity_pub_object, :note, actor: actor, visibility: visibility, in_reply_to_ap_id: reply_to&.ap_id)
  end

  def reply_chain(first, count)
    (1..count).reduce([first]) { |chain, _| chain << post_by(author, reply_to: chain.last) }
  end

  def context_of(status, headers: auth)
    get "/api/v1/statuses/#{status.id}/context", headers: headers
    expect(response).to have_http_status(:ok)
    response.parsed_body.transform_values { |statuses| statuses.pluck('id') }
  end

  it 'returns more than ten ancestors, from the root' do
    chain = reply_chain(post_by(author), 12)

    expect(context_of(chain.last)['ancestors']).to eq(chain[0..-2].map { |status| status.id.to_s })
  end

  it 'returns replies deeper than five levels' do
    chain = reply_chain(post_by(author), 7)

    expect(context_of(chain.first)['descendants']).to eq(chain[1..].map { |status| status.id.to_s })
  end

  it 'lists each post once when posts reply to each other' do
    first = post_by(author)
    second = post_by(author, reply_to: first)
    first.update_column(:in_reply_to_ap_id, second.ap_id)

    expect(context_of(first)).to eq('ancestors' => [second.id.to_s], 'descendants' => [second.id.to_s])
  end

  it 'leaves out replies by accounts the user blocked, muted or blocked the domain of' do
    root = post_by(user)
    blocked = create(:actor, :remote)
    muted = create(:actor, :remote)
    other_server = create(:actor, :remote, domain: 'blocked.example')
    create(:block, actor: user, target_actor: blocked)
    create(:mute, actor: user, target_actor: muted)
    create(:domain_block, actor: user, domain: 'blocked.example')
    shown = post_by(author, reply_to: root)
    [blocked, muted, other_server].each { |actor| post_by(actor, reply_to: root) }

    expect(context_of(root)['descendants']).to eq([shown.id.to_s])
  end

  it 'leaves out followers-only replies of accounts the user does not follow' do
    root = post_by(user)
    followed = create(:actor, :remote)
    create(:follow, :accepted, actor: user, target_actor: followed)
    shown = post_by(followed, reply_to: root, visibility: 'private')
    post_by(author, reply_to: root, visibility: 'private')

    expect(context_of(root)['descendants']).to eq([shown.id.to_s])
  end

  it 'shows logged-out viewers only public and unlisted posts' do
    root = post_by(author)
    shown = post_by(author, reply_to: root, visibility: 'unlisted')
    post_by(user, reply_to: root, visibility: 'private')
    post_by(user, reply_to: root, visibility: 'direct')

    expect(context_of(root, headers: {})['descendants']).to eq([shown.id.to_s])
  end

  it 'reads a thread with the same number of queries however many replies it has' do
    root = post_by(author)
    reply_chain(post_by(author, reply_to: root), 2)
    context_of(root)
    queries_for = lambda do
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { context_of(root) }
      count
    end
    few = queries_for.call
    reply_chain(post_by(author, reply_to: root), 6)

    expect(queries_for.call).to eq(few)
  end
end
