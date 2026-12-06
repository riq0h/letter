# frozen_string_literal: true

require 'rails_helper'

# まだ知らない他サーバのアカウントへのメンションは、投稿するときにアカウントを取りに行って記録し、
# 相手に投稿を届ける(MastodonのProcessMentionsServiceと同じ)。
# 相手のサーバへの問い合わせ(Search::RemoteResolverService)は差し替える
RSpec.describe 'Mentioning an account this server does not know yet', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:remote_resolver) { instance_double(Search::RemoteResolverService) }

  before do
    allow(Search::RemoteResolverService).to receive(:new).and_return(remote_resolver)
    allow(remote_resolver).to receive(:resolve_remote_account).and_return(nil)
  end

  def remote_actor(name, domain, attributes = {})
    create(:actor, :remote, { username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                              inbox_url: "https://#{domain}/users/#{name}/inbox" }.merge(attributes))
  end

  def answer_webfinger(acct, name, domain)
    allow(remote_resolver).to receive(:resolve_remote_account).with(acct) { remote_actor(name, domain) }
  end

  def create_status(text, params = {})
    post '/api/v1/statuses', params: { status: text }.merge(params), headers: auth
    expect(response).to have_http_status(:created)
    ActivityPubObject.find(response.parsed_body['id'])
  end

  # 実際に積まれた配送ジョブのうち、指定した種類の活動の宛先(ジョブごとのinboxの一覧)
  def queued_inboxes(activity_type)
    enqueued_jobs.select { |job| job[:job] == SendActivityJob }.filter_map do |job|
      job[:args].second if Activity.find(job[:args].first).activity_type == activity_type
    end
  end

  it 'records the mention and delivers the post to the account' do
    answer_webfinger('ren@far.example', 'ren', 'far.example')

    status = create_status('Hello @ren@far.example', visibility: 'direct')

    expect(status.mentioned_actors.map(&:ap_id)).to eq(['https://far.example/users/ren'])
    expect(queued_inboxes('Create')).to eq([['https://far.example/users/ren/inbox']])
    expect(response.parsed_body['mentions'].pluck('acct')).to eq(['ren@far.example'])
    expect(status.to_activitypub['tag']).to include(include('type' => 'Mention', 'href' => 'https://far.example/users/ren'))
  end

  it 'links and mentions the account even when its server names it differently from the handle' do
    actor = remote_actor('ren', 'social.far.example')
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@far.example').and_return(actor)
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@social.far.example').and_return(actor)

    status = create_status('Hello @ren@far.example')

    expect(status.mentioned_actors.map(&:ap_id)).to eq(['https://social.far.example/users/ren'])
    expect(status.content).to include('href="https://social.far.example/users/ren"')
    expect(queued_inboxes('Create').flatten).to include('https://social.far.example/users/ren/inbox')
  end

  it 'mentions a known account written in another case' do
    known = remote_actor('Ren', 'far.example')

    status = create_status('Hello @ren@FAR.example')

    expect(status.mentioned_actors).to eq([known])
    expect(status.content).to include(%(href="#{known.ap_id}"))
    expect(remote_resolver).not_to have_received(:resolve_remote_account)
  end

  it 'does not mention a known account whose name only appears inside a URL' do
    remote_actor('ren', 'far.example')

    status = create_status('See https://misskey.example/@ren@far.example', visibility: 'direct')

    expect(status.mentions).to be_empty
    expect(enqueued_jobs.pluck(:job)).not_to include(SendActivityJob)
    expect(response.parsed_body['mentions']).to be_empty
    expect(status.content).to include('href="https://misskey.example/@ren@far.example"')
  end

  it 'posts without the mention when the account cannot be fetched' do
    status = create_status('Hello @nobody@far.example')

    expect(status.mentions).to be_empty
    expect(status.content).to include('@nobody')
  end

  it 'fetches an account that an edit starts to mention' do
    status = create_status('Hello', visibility: 'unlisted')
    answer_webfinger('ren@far.example', 'ren', 'far.example')

    put "/api/v1/statuses/#{status.id}", params: { status: 'Hello @ren@far.example' }, headers: auth

    expect(response).to have_http_status(:ok)
    expect(status.reload.mentioned_actors.map(&:ap_id)).to eq(['https://far.example/users/ren'])
    expect(queued_inboxes('Update')).to eq([['https://far.example/users/ren/inbox']])
  end

  it 'fetches the account when a scheduled post is published' do
    answer_webfinger('ren@far.example', 'ren', 'far.example')
    scheduled = build(:scheduled_status, :due, actor: owner,
                                               params: { 'status' => 'Hello @ren@far.example', 'visibility' => 'unlisted' })
    scheduled.save!(validate: false)

    result = PublishScheduledStatusOrganizer.call(scheduled)

    expect(result).to be_success
    expect(result.status.mentioned_actors.map(&:ap_id)).to eq(['https://far.example/users/ren'])
    expect(queued_inboxes('Create')).to eq([['https://far.example/users/ren/inbox']])
  end

  it 'does not mention an account the author blocks, a blocked server or a suspended account' do
    blocked = remote_actor('aoi', 'one.example')
    create(:block, actor: owner, target_actor: blocked)
    remote_actor('sora', 'two.example')
    create(:domain_block, actor: owner, domain: 'two.example')
    remote_actor('yui', 'three.example', suspended: true)
    welcome = remote_actor('kai', 'four.example')

    status = create_status('@aoi@one.example @sora@two.example @yui@three.example @kai@four.example', visibility: 'direct')

    expect(status.mentioned_actors).to eq([welcome])
    expect(queued_inboxes('Create')).to eq([[welcome.inbox_url]])
  end
end
