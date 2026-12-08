# frozen_string_literal: true

require 'rails_helper'

# 設定画面で並べる、前のアカウント(アクターの alsoKnownAs)と記事のサイト(attributionDomains)。
# 前のアカウントのサーバは、引っ越し先の alsoKnownAs に元のアカウントが載っているときだけ引っ越しを受け付ける
# (Mastodonの AccountMigration)。変えたらプロフィールの更新(Update)を送る
RSpec.describe 'Previous accounts and article sites on the config page', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, username: 'hana', password: 'correct-horse-battery') }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) do |**args|
      sent << args[:activity]
      { success: true, code: 202 }
    end
    follower = create(:actor, :remote, domain: 'old.example', ap_id: 'https://old.example/users/hana',
                                       inbox_url: 'https://old.example/users/hana/inbox')
    create(:follow, actor: follower, target_actor: user, accepted: true)
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  def submit(actor_params)
    patch '/config', params: { config: { instance_name: 'letter' }, actor: { display_name: user.display_name }.merge(actor_params) }
  end

  def actor_document
    get "/users/#{user.username}", headers: { 'Accept' => 'application/activity+json' }
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  it 'lists the previous accounts in alsoKnownAs and sends the profile to other servers' do
    perform_enqueued_jobs(only: SendProfileUpdateJob) do
      submit(also_known_as: "https://old.example/users/hana\r\n\r\n https://older.example/users/hana ")
    end

    expect(response).to redirect_to('/config')
    expected = ['https://old.example/users/hana', 'https://older.example/users/hana']
    expect(actor_document['alsoKnownAs']).to eq(expected)
    expect(sent.find { |activity| activity['type'] == 'Update' }['object']['alsoKnownAs']).to eq(expected)

    get '/config'
    expect(response.body).to include("https://old.example/users/hana\nhttps://older.example/users/hana")
  end

  it 'refuses what is not the URI of an account, and the account itself' do
    submit(also_known_as: "@hana@old.example\nhttps://old.example/users/hana")
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t('config.invalid_also_known_as', max: ActorProfileSettings::MAX_ALSO_KNOWN_AS))

    submit(also_known_as: user.ap_id)
    expect(response).to have_http_status(:unprocessable_content)

    expect(user.reload.also_known_as).to eq([])
  end

  it 'lists the article sites in attributionDomains, written as domains' do
    submit(attribution_domains: "https://Blog.example/\n*.notes.example\n")

    expect(response).to redirect_to('/config')
    expect(actor_document['attributionDomains']).to eq(['blog.example', 'notes.example'])
  end

  it 'refuses what is not a domain' do
    submit(attribution_domains: 'blog example')

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t('config.invalid_attribution_domains', max: 200))
    expect(user.reload.attribution_domains).to eq([])
  end

  it 'takes the article sites from update_credentials as well' do
    patch '/api/v1/accounts/update_credentials', params: { attribution_domains: ['blog.example'] },
                                                 headers: bearer_headers_for(user, scopes: 'write')

    expect(response).to have_http_status(:ok)
    expect(actor_document['attributionDomains']).to eq(['blog.example'])
  end
end
