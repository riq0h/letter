# frozen_string_literal: true

require 'rails_helper'

# 引用した投稿が編集されたら、引用した人に quoted_update の通知を作る(Mastodon 4.5以降)。通知が指す投稿は
# 引用した人の投稿で、送り主は引用された投稿を編集した人。同じ投稿の前の編集の通知は、新しい通知に置き換える
RSpec.describe 'Notification about an edit of a quoted post', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) { create(:actor, :remote, domain: 'origin.example', ap_id: 'https://origin.example/users/alice') }
  let(:quoted) do
    create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/1',
                                          content: '<p>first</p>', published_at: 3.hours.ago)
  end
  let(:quoting) { create(:activity_pub_object, actor: owner, content: '<p>Look at this</p>') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:inbox_headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{author.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end
  let(:quote_policy) { { 'canQuote' => { 'automaticApproval' => ['https://www.w3.org/ns/activitystreams#Public'] } } }

  before do
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
  end

  def quote!(authorization: 'https://origin.example/quote_authorizations/1')
    create(:quote_post, actor: owner, object: quoting, quoted_object: quoted, quote_authorization_url: authorization)
  end

  def receive_edit(content, updated:, **fields)
    note = { 'id' => quoted.ap_id, 'type' => 'Note', 'attributedTo' => author.ap_id, 'content' => content,
             'updated' => updated.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }
           .merge(fields.transform_keys(&:to_s))
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{quoted.ap_id}#updates/#{SecureRandom.hex(4)}",
                 'type' => 'Update', 'actor' => author.ap_id, 'object' => note }
    post '/inbox', params: activity.to_json, headers: inbox_headers
    expect(response).to have_http_status(:accepted)
  end

  def listed(params = {})
    get '/api/v1/notifications', params: params, headers: auth
    response.parsed_body
  end

  it 'notifies the account that quoted the post, pointing at its own post' do
    quote!

    receive_edit('<p>second</p>', updated: 1.hour.ago, interactionPolicy: quote_policy)

    expect(listed.size).to eq(1)
    expect(listed.first).to include('type' => 'quoted_update')
    expect(listed.first['account']['id']).to eq(author.id.to_s)
    expect(listed.first['status']['id']).to eq(quoting.id.to_s)

    get '/api/v2/notifications', headers: auth
    group = response.parsed_body['notification_groups'].first
    expect(group).to include('type' => 'quoted_update', 'status_id' => quoting.id.to_s,
                             'sample_account_ids' => [author.id.to_s])
    expect(response.parsed_body['statuses'].pluck('id')).to eq([quoting.id.to_s])
  end

  it 'replaces the notification of an earlier edit of the same post' do
    quote!
    receive_edit('<p>second</p>', updated: 2.hours.ago)
    earlier = Notification.find_by!(account: owner, notification_type: 'quoted_update')

    receive_edit('<p>third</p>', updated: 1.hour.ago)

    later = Notification.where(account: owner, notification_type: 'quoted_update')
    expect(later.count).to eq(1)
    expect(later.first.id).to be > earlier.id
  end

  it 'follows the types and exclude_types of the list' do
    quote!
    receive_edit('<p>second</p>', updated: 1.hour.ago)

    expect(listed(types: ['quoted_update']).size).to eq(1)
    expect(listed(exclude_types: ['quoted_update'])).to be_empty
    expect(listed(types: ['update'])).to be_empty
  end

  it 'does not notify about a quote that still waits for the approval of the author' do
    quote!(authorization: nil)

    receive_edit('<p>second</p>', updated: 1.hour.ago, interactionPolicy: quote_policy)

    expect(Notification.where(account: owner)).to be_empty
  end

  it 'notifies about a quote of a post from a server that has no approval of quotes' do
    quote!(authorization: nil)

    receive_edit('<p>second</p>', updated: 1.hour.ago)

    expect(Notification.where(account: owner).pluck(:notification_type)).to eq(['quoted_update'])
  end

  it 'does not notify about an update that changes nothing a reader sees' do
    quote!

    receive_edit('<p>first</p>', updated: 1.hour.ago)

    expect(Notification.where(account: owner)).to be_empty
  end

  it 'pushes the notification to a subscription that asked for this type' do
    quote!
    subscription = create(:web_push_subscription, actor: owner)
    subscription.update!(alerts: { 'quoted_update' => true })

    expect { receive_edit('<p>second</p>', updated: 1.hour.ago) }
      .to have_enqueued_job(SendWebPushNotificationJob).with(subscription.id, 'quoted_update', any_args)
  end
end
