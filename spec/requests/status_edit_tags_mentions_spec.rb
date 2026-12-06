# frozen_string_literal: true

require 'rails_helper'

# 自分の投稿を編集すると、本文から消したハッシュタグ・メンションを投稿から外す
# (MastodonのUpdateStatusServiceが、本文からタグとメンションを作り直すのと同じ)
RSpec.describe 'Editing the hashtags and mentions of a status', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }
  let!(:alice) { remote_actor('alice', 'far.example') }
  let(:deliveries) { [] }

  before do
    # 配送は保存の確定の後に積む。テストでは外側のトランザクションが確定しないので、積む前に受け取る
    allow_any_instance_of(ActivityPubObject).to receive(:enqueue_send_activity) do |_status, activity, inboxes|
      deliveries << [activity, inboxes]
    end
  end

  def remote_actor(name, domain)
    create(:actor, :remote, username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                            inbox_url: "https://#{domain}/users/#{name}/inbox")
  end

  def create_status(text, params = {})
    post '/api/v1/statuses', params: { status: text }.merge(params), headers: auth
    expect(response).to have_http_status(:created)
    ActivityPubObject.find(response.parsed_body['id'])
  end

  def edit(status, text, params = {})
    put "/api/v1/statuses/#{status.id}", params: { status: text }.merge(params), headers: auth
    expect(response).to have_http_status(:ok)
    status.reload
  end

  # 編集を伝えたUpdateの宛先(編集ごと)
  def update_inboxes
    deliveries.select { |activity, _| activity.activity_type == 'Update' }.map(&:last)
  end

  # 削除を伝えたDeleteの宛先
  def delete_inboxes
    deliveries.select { |activity, _| activity.activity_type == 'Delete' }.flat_map(&:last)
  end

  it 'removes a hashtag taken out of the text from the status, its tag timeline and the federated document' do
    status = create_status('Morning #coffee #tea')

    edit(status, 'Morning #tea')

    expect(response.parsed_body['tags'].pluck('name')).to eq(['tea'])
    expect(status.tags.pluck(:name)).to eq(['tea'])
    expect(status.to_activitypub['tag'].pluck('name')).to eq(['#tea'])
    expect(Tag.find_by(name: 'coffee').usage_count).to eq(0)
    get '/api/v1/timelines/tag/coffee', headers: auth
    expect(response.parsed_body.pluck('id')).not_to include(status.id.to_s)
  end

  it 'removes a mention taken out of the text from the status and the federated document' do
    status = create_status('Hello @alice@far.example')

    edit(status, 'Hello everyone')

    expect(response.parsed_body['mentions']).to eq([])
    expect(status.mentions).to be_empty
    document = status.to_activitypub
    expect(document['tag']).to be_empty
    expect(document['cc']).not_to include(alice.ap_id)
  end

  it 'returns the hashtags and mentions that the edit adds' do
    status = create_status('Hello')

    edit(status, 'Hello @alice@far.example #tea')

    expect(response.parsed_body['tags'].pluck('name')).to eq(['tea'])
    expect(response.parsed_body['mentions'].pluck('acct')).to eq(['alice@far.example'])
  end

  it 'returns the status without the poll that the edit removes' do
    status = create_status('Tea or coffee?', poll: { options: %w[Tea Coffee], expires_in: 86_400 })

    edit(status, 'Tea or coffee? (closed)')

    expect(response.parsed_body['poll']).to be_nil
  end

  it 'removes the hashtags and mentions when the edit leaves only the attachments' do
    media = create(:media_attachment, actor: owner)
    status = create_status('Look @alice@far.example #cats', media_ids: [media.id])

    edit(status, '', media_ids: [media.id])

    expect(status.tags).to be_empty
    expect(status.mentions).to be_empty
  end

  describe 'delivering the edit' do
    # 公開・未収載の投稿は、外したメンションの相手にも写しがあるので、外した編集は届ける
    it 'sends the Update that removes a mention from a public status to that account' do
      status = create_status('Hello @alice@far.example')

      edit(status, 'Hello everyone')

      expect(update_inboxes).to eq([[alice.inbox_url]])
    end

    it 'does not send later edits to the account that is no longer mentioned' do
      status = create_status('Hello @alice@far.example')
      edit(status, 'Hello everyone')
      deliveries.clear

      edit(status, 'Hello again')

      expect(update_inboxes.flatten).not_to include(alice.inbox_url)
    end

    it 'does not send the new text of a direct message to the account removed from it' do
      bob = remote_actor('bob', 'near.example')
      status = create_status('Hi @alice@far.example @bob@near.example', visibility: 'direct')

      edit(status, 'Hi @bob@near.example')

      expect(update_inboxes).to eq([[bob.inbox_url]])
    end

    # ブロックした相手・ドメインブロックしたサーバの相手へのメンションは、本文に残っていても外れる。
    # 外した編集も届けない(MastodonのProcessMentionsServiceは、ブロックした相手へのメンションを消し、届けない)
    it 'does not send the edit to the accounts that the author blocked or whose server the author blocked' do
      bob = remote_actor('bob', 'near.example')
      status = create_status('Hello @alice@far.example @bob@near.example')
      create(:block, actor: owner, target_actor: alice)
      create(:domain_block, actor: owner, domain: 'near.example')

      edit(status, 'Hello again @alice@far.example @bob@near.example')

      expect(update_inboxes.flatten).not_to include(alice.inbox_url, bob.inbox_url)
      expect(status.mentions).to be_empty
    end
  end

  describe 'delivering the deletion' do
    # 外した相手のサーバにも、メンションした版の写しが残っている(Mastodonは外したメンションを残し、削除も届ける)
    it 'sends the deletion of a direct message to the account that an edit removed from it' do
      bob = remote_actor('bob', 'near.example')
      status = create_status('Hi @alice@far.example @bob@near.example', visibility: 'direct')
      edit(status, 'Hi @bob@near.example')

      delete "/api/v1/statuses/#{status.id}", headers: auth

      expect(response).to have_http_status(:ok)
      expect(delete_inboxes).to contain_exactly(alice.inbox_url, bob.inbox_url)
    end
  end
end
