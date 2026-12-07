# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントを見分けるのは id(ap_id)で、ハンドル(user@domain)はその時々の名前として扱う
# (MastodonのActivityPub::ProcessAccountServiceの rename_account!・rename_conflicting_account!・check_webfinger! と同じ)。
# - 同じハンドルを名乗る別の id の文書は、WebFingerでそのハンドルが新しい id を指すと確かめられたときだけ、
#   そのハンドルのアカウントの記録を新しい id に付け替える。確かめられなければ、付け替えも登録もしない
# - 知っているアカウントのハンドルは、WebFingerで折り返して同じ id が返ると確かめられたときだけ変える
# WebFingerの応答は差し替える(stub_webfinger)
RSpec.describe 'Handles of remote accounts', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor, local: true) }
  let(:pem) { OpenSSL::PKey::RSA.new(2048).public_key.to_pem }
  let(:list) { create(:list, actor: owner) }
  let(:mika_uri) { 'https://far.example/users/1001' }
  let!(:mika) { known_account('mika', mika_uri) }

  before { connect_with_owner(mika) }

  def document(uri, name, extra = {})
    { 'id' => uri, 'type' => 'Person', 'preferredUsername' => name, 'name' => "#{name} (profile)",
      'inbox' => "#{uri}/inbox", 'outbox' => "#{uri}/outbox",
      'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => pem } }.merge(extra)
  end

  def known_account(name, uri, **attributes)
    create(:actor, :remote, username: name, domain: URI.parse(uri).host, ap_id: uri, inbox_url: "#{uri}/inbox",
                            display_name: name, **attributes)
  end

  # 所有者がフォローし、フォローされ、リストに入れ、投稿と通知を受け取っている相手にする
  def connect_with_owner(actor)
    create(:follow, :accepted, actor: owner, target_actor: actor)
    create(:follow, :accepted, actor: actor, target_actor: owner)
    create(:list_membership, list: list, actor: actor)
    post = create(:activity_pub_object, actor: actor, local: false, ap_id: "#{actor.ap_id}/statuses/1")
    create(:notification, account: owner, from_account: actor, activity_id: post.id.to_s)
  end

  # フォローは、成立したものも申し込み中のものも数える
  def owner_records_with(actor)
    { following: Follow.where(actor: owner, target_actor: actor).count,
      followers: Follow.where(actor: actor, target_actor: owner, accepted: true).count,
      listed: ListMembership.where(list: list, actor: actor).count,
      posts: ActivityPubObject.where(actor: actor).count,
      notifications: Notification.where(account: owner, from_account: actor).count }
  end

  def every_record
    { following: 1, followers: 1, listed: 1, posts: 1, notifications: 1 }
  end

  def no_record
    every_record.transform_values { 0 }
  end

  # 取得した文書からアカウントを登録する(署名の確認・検索・メンションの解決で、知らないアカウントに出会ったとき)
  def register(document)
    ActorFetcher.new.create_actor_from_data(document['id'], document)
  end

  # 署名を確かめた本人からのプロフィールの更新(Update)が届く
  def deliver_update(actor, document)
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{actor.ap_id}#updates/#{SecureRandom.hex(4)}",
                 'type' => 'Update', 'actor' => actor.ap_id, 'object' => document }
    headers = { 'Content-Type' => 'application/activity+json',
                'Signature' => %(keyId="#{actor.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
    post '/inbox', params: activity.to_json, headers: headers
    expect(response).to have_http_status(:accepted)
  end

  # 相手のサーバが返すアカウントの文書(id ごと)。ほかの取得には答えない
  def serve_documents(*documents)
    allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(nil)
    documents.each { |doc| allow(ActivityPubHttpClient).to receive(:fetch_verified).with(doc['id']).and_return(doc) }
  end

  # 更新が届き、積まれたジョブ(文書を取り直して、ハンドルを確かめる)まで終わる。相手のサーバは、届いたのと同じ文書を返す。
  # others: ほかのアカウントについて、相手のサーバが返す文書
  def receive_update(actor, document, others: [])
    serve_documents(document, *others)
    perform_enqueued_jobs(only: RefreshRemoteActorJob) { deliver_update(actor, document) }
  end

  def owner_follow_of(actor)
    Follow.find_by!(actor: owner, target_actor: actor)
  end

  def account_json(actor)
    get "/api/v1/accounts/#{actor.id}", headers: bearer_headers_for(owner)
    response.parsed_body
  end

  def mentioned_ids(text)
    post '/api/v1/statuses', params: { status: text }, headers: bearer_headers_for(owner)
    expect(response).to be_successful
    response.parsed_body['mentions'].pluck('id')
  end

  describe 'a document of a new id that names a handle another account holds' do
    let(:newcomer_uri) { 'https://far.example/users/2002' }
    let(:newcomer) { document(newcomer_uri, 'mika') }

    def expect_no_takeover
      expect(Actor.find_by(ap_id: newcomer_uri)).to be_nil
      expect(mika.reload).to have_attributes(ap_id: mika_uri, acct: 'mika@far.example', inbox_url: "#{mika_uri}/inbox")
      expect(owner_records_with(mika)).to eq(every_record)
      expect(owner_follow_of(mika)).to be_accepted
    end

    # 相手のサーバがデータを失った・実装を替えたなどで、同じハンドルのアカウントの id が変わった
    it 'moves the account that holds the handle to the new id when WebFinger answers with it, keeping every record' do
      stub_webfinger('mika@far.example' => newcomer_uri)

      expect { register(newcomer) }.not_to change(Actor, :count)

      expect(mika.reload).to have_attributes(ap_id: newcomer_uri, acct: 'mika@far.example', inbox_url: "#{newcomer_uri}/inbox",
                                             public_key: pem, display_name: 'mika (profile)', invalid_handle?: false)
      expect(owner_records_with(mika)).to eq(every_record)
      expect(Actor.find_by(ap_id: mika_uri)).to be_nil
      expect(account_json(mika)).to include('id' => mika.id.to_s, 'acct' => 'mika@far.example', 'uri' => newcomer_uri)
      expect(account_json(mika)).not_to have_key('invalid_handle')
    end

    it 'asks the new id for the follow again, keeping the settings of the follow' do
      owner_follow_of(mika).update!(show_reblogs: false, notify: true, languages: ['ja'])
      previous_request = owner_follow_of(mika).follow_activity_ap_id
      sent = []
      allow(ActivitySender).to receive(:new).and_return(instance_double(ActivitySender).tap do |sender|
        allow(sender).to receive(:send_activity) do |activity:, target_inbox:, **|
          sent << [activity, target_inbox]
          { success: true, code: 202 }
        end
      end)
      stub_webfinger('mika@far.example' => newcomer_uri)

      perform_enqueued_jobs(only: SendFollowJob) { register(newcomer) }

      follow = owner_follow_of(mika)
      expect(follow).to have_attributes(accepted: false, show_reblogs: false, notify: true, languages: ['ja'])
      expect(follow.follow_activity_ap_id).not_to eq(previous_request)
      expect(sent).to contain_exactly(
        [hash_including('type' => 'Follow', 'id' => follow.follow_activity_ap_id, 'actor' => owner.ap_id, 'object' => newcomer_uri),
         "#{newcomer_uri}/inbox"]
      )
    end

    it 'neither registers nor moves anything when WebFinger still answers with the old id' do
      stub_webfinger('mika@far.example' => mika_uri)

      expect { register(newcomer) }.to raise_error(ActivityPub::ActorFetchError, /WebFinger does not confirm/)

      expect_no_takeover
    end

    it 'neither registers nor moves anything when WebFinger does not answer' do
      stub_webfinger

      expect { register(newcomer) }.to raise_error(ActivityPub::ActorFetchError)

      expect_no_takeover
      expect(webfinger_requests).to eq(['mika@far.example'])
    end

    it 'neither registers nor moves anything when WebFinger names another handle that does not answer with the new id' do
      stub_webfinger('mika@far.example' => { subject: 'acct:mika@other.example', href: newcomer_uri },
                     'mika@other.example' => 'https://other.example/users/mika')

      expect { register(newcomer) }.to raise_error(ActivityPub::ActorFetchError)

      expect_no_takeover
    end

    it 'treats a user name that differs only in case as the same handle' do
      stub_webfinger('Mika@far.example' => { subject: 'acct:mika@far.example', href: mika_uri })

      expect { register(document(newcomer_uri, 'Mika')) }.to raise_error(ActivityPub::ActorFetchError)

      expect(Actor.where(domain: 'far.example').pluck(:ap_id)).to eq([mika_uri])
    end

    # 前の人が改名したことをこのサーバが知っていれば、前のハンドルを取った人は別のアカウントとして現れる
    it 'registers a separate account when this server knows the old holder has moved to another name' do
      stub_webfinger('mikan@far.example' => mika_uri, 'mika@far.example' => newcomer_uri)
      receive_update(mika, document(mika_uri, 'mikan'))

      registered = register(newcomer)

      expect(registered.id).not_to eq(mika.id)
      expect(mika.reload).to have_attributes(ap_id: mika_uri, acct: 'mikan@far.example')
      expect(owner_records_with(mika)).to eq(every_record)
      expect(owner_records_with(registered)).to eq(no_record)
      expect(mentioned_ids('@mikan@far.example and @mika@far.example')).to contain_exactly(mika.id.to_s, registered.id.to_s)
    end
  end

  describe 'a known account whose document names another handle' do
    it 'is renamed when WebFinger answers with its id, and can be mentioned by the new name' do
      stub_webfinger('mikan@far.example' => mika_uri)

      receive_update(mika, document(mika_uri, 'mikan'))

      expect(mika.reload).to have_attributes(ap_id: mika_uri, acct: 'mikan@far.example', display_name: 'mikan (profile)')
      expect(owner_records_with(mika)).to eq(every_record)
      expect(account_json(mika)).to include('username' => 'mikan', 'acct' => 'mikan@far.example')
      expect(mentioned_ids('Hello @mikan@far.example')).to eq([mika.id.to_s])
    end

    it 'keeps its name when WebFinger answers with another account, and still takes the rest of the profile' do
      stub_webfinger('mikan@far.example' => 'https://far.example/users/3003')

      receive_update(mika, document(mika_uri, 'mikan'))

      expect(mika.reload).to have_attributes(acct: 'mika@far.example', display_name: 'mikan (profile)')
    end

    it 'keeps its name when WebFinger does not answer' do
      stub_webfinger

      receive_update(mika, document(mika_uri, 'mikan'))

      expect(mika.reload.acct).to eq('mika@far.example')
      expect(webfinger_requests).to eq(['mikan@far.example'])
    end

    it 'asks nothing of the other server while the handle stays the same' do
      stub_webfinger

      deliver_update(mika, document(mika_uri, 'mika', 'webfinger' => 'acct:mika@far.example'))

      expect(mika.reload).to have_attributes(acct: 'mika@far.example', display_name: 'mika (profile)')
      expect(RefreshRemoteActorJob).not_to have_been_enqueued
      expect(webfinger_requests).to be_empty
    end

    it 'takes the profile at once and leaves the check of the new handle to a job' do
      stub_webfinger('mikan@far.example' => mika_uri)

      deliver_update(mika, document(mika_uri, 'mikan'))

      expect(mika.reload).to have_attributes(acct: 'mika@far.example', display_name: 'mikan (profile)')
      expect(webfinger_requests).to be_empty
      expect(RefreshRemoteActorJob).to have_been_enqueued.with(mika.id)
    end

    # Update はフォロワーにしか配られないので、フォローしていない相手の改名は、新しい名前で引いたときに知る
    it 'is renamed when the owner mentions it by the new name' do
      stub_webfinger('mikan@far.example' => mika_uri)
      serve_documents(document(mika_uri, 'mikan'))

      expect(mentioned_ids('Hi @mikan@far.example')).to eq([mika.id.to_s])

      expect(mika.reload).to have_attributes(acct: 'mikan@far.example', display_name: 'mikan (profile)')
      expect(owner_records_with(mika)).to eq(every_record)
    end

    it 'is renamed when the owner searches for the new name' do
      stub_webfinger('mikan@far.example' => mika_uri)
      serve_documents(document(mika_uri, 'mikan'))

      get '/api/v2/search', params: { q: '@mikan@far.example', resolve: true, type: 'accounts' }, headers: bearer_headers_for(owner)

      expect(response.parsed_body['accounts'].map { |account| account.slice('id', 'acct') })
        .to eq([{ 'id' => mika.id.to_s, 'acct' => 'mikan@far.example' }])
    end

    it 'keeps its name when it is searched for by a name its own server does not confirm' do
      stub_webfinger('mikan@far.example' => mika_uri)
      serve_documents(document(mika_uri, 'mika'))

      get '/api/v2/search', params: { q: '@mikan@far.example', resolve: true, type: 'accounts' }, headers: bearer_headers_for(owner)

      expect(mika.reload.acct).to eq('mika@far.example')
      expect(webfinger_requests).to eq(['mikan@far.example'])
    end

    it 'queues the check once while updates naming another handle keep arriving', :memory_cache do
      stub_webfinger

      2.times { deliver_update(mika, document(mika_uri, 'mikan')) }

      expect(RefreshRemoteActorJob).to have_been_enqueued.with(mika.id).once
    end

    # 改名した先のハンドルを、知っている別のアカウントが持っていた(MastodonのProcessAccountService#rename_conflicting_account!)
    it 'takes over a handle another known account held, leaving that account with its records under an invalid handle' do
      nori = known_account('nori', 'https://far.example/users/4004')
      stub_webfinger('mika@far.example' => nori.ap_id)

      receive_update(nori, document(nori.ap_id, 'mika'), others: [document(mika_uri, 'mika')])

      expect(nori.reload.acct).to eq('mika@far.example')
      expect(mika.reload).to have_attributes(ap_id: mika_uri, acct: "#{mika.id}@handle.invalid", display_name: 'mika (profile)')
      expect(owner_records_with(mika)).to eq(every_record)
      expect(owner_follow_of(mika)).to be_accepted
      expect(owner_records_with(nori)).to eq(no_record)
      expect(account_json(mika)).to include('username' => mika.id.to_s, 'acct' => "#{mika.id}@handle.invalid",
                                            'invalid_handle' => true, 'uri' => mika_uri)
      expect(Actor.find_handle(mika.id.to_s, 'handle.invalid')).to be_nil
      expect(Actor.find_handle('mika', 'far.example')).to eq(nori)
    end

    it 'gives the account that lost its handle the name it has moved to, once its document is fetched again' do
      nori = known_account('nori', 'https://far.example/users/4004')
      stub_webfinger('mika@far.example' => nori.ap_id, 'mikan@far.example' => mika_uri)

      receive_update(nori, document(nori.ap_id, 'mika'), others: [document(mika_uri, 'mikan')])

      expect(mika.reload).to have_attributes(ap_id: mika_uri, acct: 'mikan@far.example', invalid_handle?: false)
      expect(owner_records_with(mika)).to eq(every_record)
      expect(mentioned_ids('@mikan@far.example and @mika@far.example')).to contain_exactly(mika.id.to_s, nori.id.to_s)
    end

    it 'fetches the account that lost its handle again, even right after checking another handle it named', :memory_cache do
      stub_webfinger
      receive_update(mika, document(mika_uri, 'mikan'))
      expect(mika.reload.acct).to eq('mika@far.example')

      nori = known_account('nori', 'https://far.example/users/4004')
      stub_webfinger('mika@far.example' => nori.ap_id, 'mikan@far.example' => mika_uri)
      receive_update(nori, document(nori.ap_id, 'mika'), others: [document(mika_uri, 'mikan')])

      expect(nori.reload.acct).to eq('mika@far.example')
      expect(mika.reload.acct).to eq('mikan@far.example')
      expect(owner_records_with(mika)).to eq(every_record)
    end

    # MastodonのResolveAccountServiceと同じく、「<id>@handle.invalid」で引ける。WebFingerは引かない
    it 'looks up and finds the account that lost its handle by its invalid handle' do
      nori = known_account('nori', 'https://far.example/users/4004')
      stub_webfinger('mika@far.example' => nori.ap_id)
      receive_update(nori, document(nori.ap_id, 'mika'), others: [document(mika_uri, 'mika')])
      asked_before = webfinger_requests.size

      get '/api/v1/accounts/lookup', params: { acct: "#{mika.id}@handle.invalid" }, headers: bearer_headers_for(owner)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('id' => mika.id.to_s, 'acct' => "#{mika.id}@handle.invalid")

      get '/api/v2/search', params: { q: "@#{mika.id}@handle.invalid", resolve: true, type: 'accounts' },
                            headers: bearer_headers_for(owner)
      expect(response.parsed_body['accounts'].pluck('id')).to eq([mika.id.to_s])

      get '/api/v1/accounts/lookup', params: { acct: "#{nori.id}@handle.invalid" }, headers: bearer_headers_for(owner)
      expect(response).to have_http_status(:not_found)

      get '/api/v1/accounts/lookup', params: { acct: "0#{mika.id}@handle.invalid" }, headers: bearer_headers_for(owner)
      expect(response).to have_http_status(:not_found)
      expect(webfinger_requests.size).to eq(asked_before)
    end

    it 'does not count the invalid handle as a domain of another server' do
      nori = known_account('nori', 'https://far.example/users/4004')
      stub_webfinger('mika@far.example' => nori.ap_id)
      receive_update(nori, document(nori.ap_id, 'mika'), others: [document(mika_uri, 'mika')])
      expect(mika.reload).to be_invalid_handle

      get '/api/v1/instance/peers'
      expect(response.parsed_body).to eq(['far.example'])

      get '/api/v1/instance'
      expect(response.parsed_body.dig('stats', 'domain_count')).to eq(1)

      admin = create(:actor, :admin, local: true)
      get '/api/v1/admin/dashboard', headers: bearer_headers_for(admin, scopes: 'admin:read')
      expect(response.parsed_body.dig('stats', 'domain_count')).to eq(1)
    end
  end

  # FEP-2c59: 文書の webfinger が名乗るハンドルは、id のホストと違うドメインでもよい。WebFingerで確かめてから使う
  describe 'a document that carries its handle in webfinger' do
    let(:uri) { 'https://social.wide.example/users/sora' }

    it 'registers the account under that handle when WebFinger at its domain answers with the same id' do
      stub_webfinger('sora@wide.example' => uri)

      sora = register(document(uri, 'sora', 'webfinger' => 'acct:sora@wide.example'))

      expect(sora).to have_attributes(ap_id: uri, acct: 'sora@wide.example')
      expect(Actor.find_handle('sora', 'wide.example')).to eq(sora)
    end

    it 'registers the account under the host of its id when WebFinger answers with another id' do
      stub_webfinger('sora@wide.example' => 'https://wide.example/users/someone-else')

      sora = register(document(uri, 'sora', 'webfinger' => 'sora@wide.example'))

      expect(sora).to have_attributes(ap_id: uri, acct: 'sora@social.wide.example')
    end

    it 'registers the account under the host of its id when the value cannot be read as a handle' do
      stub_webfinger

      sora = register(document(uri, 'sora', 'webfinger' => { 'href' => 'acct:sora@wide.example' }))

      expect(sora.acct).to eq('sora@social.wide.example')
      expect(webfinger_requests).to be_empty
    end

    it 'does not let an account name itself as an account of this server' do
      local_domain = Rails.application.config.activitypub.domain
      stub_webfinger("#{owner.username}@#{local_domain}" => uri)

      sora = register(document(uri, 'sora', 'webfinger' => "#{owner.username}@#{local_domain}"))

      expect(sora.acct).to eq('sora@social.wide.example')
      expect(Actor.find_handle(owner.username, local_domain)).to eq(owner)
    end

    it 'moves a known account to that handle, and asks WebFinger only once' do
      sora = known_account('sora', uri)
      stub_webfinger('sora@wide.example' => uri)

      2.times { receive_update(sora, document(uri, 'sora', 'webfinger' => 'sora@wide.example')) }

      expect(sora.reload.acct).to eq('sora@wide.example')
      expect(webfinger_requests).to eq(['sora@wide.example'])
    end
  end

  # webfinger を出さないサーバでも、WebFingerの応答が別のドメインのハンドルを名乗るなら、そのハンドルでもう1回確かめて使う
  describe 'a server whose WebFinger answers with a handle on another domain' do
    let(:uri) { 'https://social.wide.example/users/77' }
    let(:answers) do
      { 'umi@social.wide.example' => { subject: 'acct:umi@wide.example', href: uri }, 'umi@wide.example' => uri }
    end

    it 'renames a known account to the handle the server names, and does not ask again while the name stays' do
      sora = known_account('sora', uri)
      stub_webfinger(answers)

      2.times { receive_update(sora, document(uri, 'umi')) }

      expect(sora.reload.acct).to eq('umi@wide.example')
      expect(webfinger_requests).to eq(['umi@social.wide.example', 'umi@wide.example'])
    end

    # ハンドルのドメインが id のホストと違うまま記録されているアカウント
    it 'learns the host of an account known under the other domain, and does not ask again' do
      umi = known_account('umi', uri, domain: 'wide.example')
      create(:domain_block, actor: owner, domain: 'social.wide.example')
      stub_webfinger(answers)

      2.times { receive_update(umi, document(uri, 'umi')) }

      expect(umi.reload.acct).to eq('umi@wide.example')
      expect(webfinger_requests).to eq(['umi@social.wide.example', 'umi@wide.example'])
      expect(owner.domain_blocking?(umi)).to be(true)
    end

    it 'keeps the name when the second answer points to another account' do
      sora = known_account('sora', uri)
      stub_webfinger(answers.merge('umi@wide.example' => 'https://wide.example/users/other'))

      receive_update(sora, document(uri, 'umi'))

      expect(sora.reload.acct).to eq('sora@social.wide.example')
    end
  end

  # ドメインブロックは、ハンドルのドメインと id のホストのどちらに当たっても効く
  describe 'domain blocks and accounts whose handle is not on the host of their id' do
    let(:uri) { 'https://social.wide.example/users/sora' }
    let(:sora) { known_account('sora', uri) }

    def domain_blocking?(actor)
      get '/api/v1/accounts/relationships', params: { id: [actor.id] }, headers: bearer_headers_for(owner)
      response.parsed_body.first['domain_blocking']
    end

    def visible_post_authors
      UserTimelineQuery.new(owner).apply(ActivityPubObject.joins(:actor)).map(&:actor)
    end

    def move_to_other_domain
      stub_webfinger('sora@wide.example' => uri)
      receive_update(sora, document(uri, 'sora', 'webfinger' => 'sora@wide.example'))
      expect(sora.reload.acct).to eq('sora@wide.example')
    end

    it 'keeps a block of the server in force after the account moves its handle to another domain' do
      create(:activity_pub_object, actor: sora, local: false, ap_id: "#{uri}/statuses/1")
      create(:domain_block, actor: owner, domain: 'social.wide.example')
      move_to_other_domain

      expect(domain_blocking?(sora)).to be(true)
      expect(visible_post_authors).not_to include(sora)
      expect(UserTimelineQuery.new(owner).hidden_author?(sora)).to be(true)
    end

    it 'applies a block of the domain in the handle' do
      create(:activity_pub_object, actor: sora, local: false, ap_id: "#{uri}/statuses/1")
      move_to_other_domain
      create(:domain_block, actor: owner, domain: 'wide.example')

      expect(domain_blocking?(sora)).to be(true)
      expect(visible_post_authors).not_to include(sora)
    end

    it 'keeps a block of the server in force for an account that lost its handle' do
      create(:domain_block, actor: owner, domain: 'far.example')
      nori = known_account('nori', 'https://far.example/users/4004')
      stub_webfinger('mika@far.example' => nori.ap_id)
      receive_update(nori, document(nori.ap_id, 'mika'), others: [document(mika_uri, 'mika')])

      expect(mika.reload.acct).to eq("#{mika.id}@handle.invalid")
      expect(domain_blocking?(mika)).to be(true)
      expect(visible_post_authors).not_to include(mika)
    end

    it 'removes the follows with such an account when its server is blocked' do
      move_to_other_domain
      connect_with_owner(sora)

      perform_enqueued_jobs(only: AfterDomainBlockJob) { create(:domain_block, actor: owner, domain: 'social.wide.example') }

      expect(owner_records_with(sora)).to include(following: 0, followers: 0)
      expect(owner_records_with(mika)).to eq(every_record)
    end

    it 'removes the notifications from such an account when its server is blocked' do
      move_to_other_domain
      connect_with_owner(sora)

      post '/api/v1/domain_blocks', params: { domain: 'social.wide.example' }, headers: bearer_headers_for(owner)

      expect(response).to have_http_status(:created)
      expect(owner_records_with(sora)).to include(notifications: 0)
      expect(owner_records_with(mika)).to eq(every_record)
    end

    # handle.invalid はどのサーバのものでもない。ブロックできると、ハンドルを失った相手すべての通知とフォローが消える
    context 'with accounts that lost their handles on different servers' do
      let(:kai) { known_account('kai', 'https://near.example/users/7') }

      before do
        connect_with_owner(kai)
        [mika, kai].each(&:invalidate_handle!)
      end

      it 'refuses to block the domain of lost handles and keeps every record with those accounts' do
        perform_enqueued_jobs(only: AfterDomainBlockJob) do
          post '/api/v1/domain_blocks', params: { domain: 'Handle.Invalid' }, headers: bearer_headers_for(owner)
        end

        expect(response).to have_http_status(:unprocessable_content)
        get '/api/v1/domain_blocks', headers: bearer_headers_for(owner)
        expect(response.parsed_body).to eq([])
        expect(owner_records_with(mika)).to eq(every_record)
        expect(owner_records_with(kai)).to eq(every_record)
        expect(SendRejectFollowJob).not_to have_been_enqueued
      end

      it 'touches none of those accounts through a block of that domain saved before it was refused' do
        DomainBlock.new(actor: owner, domain: 'handle.invalid').save!(validate: false)

        perform_enqueued_jobs(only: AfterDomainBlockJob) do
          post '/api/v1/domain_blocks', params: { domain: 'handle.invalid' }, headers: bearer_headers_for(owner)
          AfterDomainBlockJob.perform_later(owner.id, 'handle.invalid')
        end

        expect(owner_records_with(mika)).to eq(every_record)
        expect(owner_records_with(kai)).to eq(every_record)
        expect(SendRejectFollowJob).not_to have_been_enqueued
        expect(domain_blocking?(kai)).to be(false)
        expect(visible_post_authors).to include(mika, kai)
      end
    end
  end
end
