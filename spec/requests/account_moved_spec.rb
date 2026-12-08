# frozen_string_literal: true

require 'rails_helper'

# 引っ越したアカウントは、API の Account の moved に引っ越し先のアカウントを出す(MastodonのREST::AccountSerializerと
# 同じ。入れ子は1段)。引っ越し先を記録するのは、受け付けた Move か、アカウントの文書の movedTo で、
# 引っ越し先が元のアカウントを別名(alsoKnownAs)に挙げていると確かめたときだけ
RSpec.describe 'Moved accounts', type: :request do
  include ActiveJob::TestHelper

  let(:me) { create(:actor) }
  let(:auth) { bearer_headers_for(me, scopes: 'read') }
  let(:old_uri) { 'https://old.example/users/kana' }
  let(:new_uri) { 'https://new.example/users/kana' }
  let(:old) do
    create(:actor, :remote, ap_id: old_uri, username: 'kana', domain: 'old.example', inbox_url: "#{old_uri}/inbox")
  end
  let(:target) do
    create(:actor, :remote, ap_id: new_uri, username: 'kana', domain: 'new.example', inbox_url: "#{new_uri}/inbox",
                            raw_data: { 'type' => 'Person', 'alsoKnownAs' => [old_uri] }.to_json)
  end
  let(:fetcher) { instance_double(ActorFetcher) }

  before do
    # 引っ越し先は取りに行かず、記録してある文書を使う
    allow(ActorFetcher).to receive(:new).and_return(fetcher)
    allow(fetcher).to receive(:refresh) { |actor| actor }
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
  end

  def moved_of(actor)
    get "/api/v1/accounts/#{actor.id}", headers: auth
    expect(response).to have_http_status(:ok)
    response.parsed_body['moved']
  end

  def deliver_profile(document)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{old_uri}#updates/#{SecureRandom.hex(4)}",
                 'type' => 'Update', 'actor' => old_uri, 'object' => document }
    headers = { 'Content-Type' => 'application/activity+json',
                'Signature' => %(keyId="#{old_uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
    post '/inbox', params: activity.to_json, headers: headers
    expect(response).to have_http_status(:accepted)
  end

  def old_document(extra = {})
    { 'id' => old_uri, 'type' => 'Person', 'preferredUsername' => 'kana', 'inbox' => "#{old_uri}/inbox",
      'outbox' => "#{old_uri}/outbox",
      'publicKey' => { 'id' => "#{old_uri}#main-key", 'owner' => old_uri, 'publicKeyPem' => old.public_key } }.merge(extra)
  end

  describe 'after a Move' do
    it 'shows the new account' do
      target
      ProcessAccountMoveJob.perform_now(old.id, new_uri)

      expect(moved_of(old)).to include('id' => target.id.to_s, 'acct' => 'kana@new.example', 'url' => be_present)
    end

    it 'nests only one level, even when the new account has moved again' do
      newest = create(:actor, :remote, ap_id: 'https://newest.example/users/kana', domain: 'newest.example')
      target.update_column(:moved_to_actor_id, newest.id)
      ProcessAccountMoveJob.perform_now(old.id, new_uri)

      moved = moved_of(old)
      expect(moved['id']).to eq(target.id.to_s)
      expect(moved).not_to have_key('moved')
      expect(moved_of(target)['id']).to eq(newest.id.to_s)
    end

    it 'does not show a new account that does not list the old one as an alias' do
      target.update!(raw_data: { 'type' => 'Person' }.to_json)
      ProcessAccountMoveJob.perform_now(old.id, new_uri)

      expect(moved_of(old)).to be_nil
    end

    it 'does not move to a suspended account' do
      target.update!(suspended: true)
      ProcessAccountMoveJob.perform_now(old.id, new_uri)

      expect(moved_of(old)).to be_nil
    end

    # 前のアカウントからこのサーバのアカウントへの引っ越し。フォローなどは付け替えない(自分自身をフォローしない)
    it 'shows the account of this server that lists the old one, without following itself' do
      me.update!(also_known_as: [old_uri])
      create(:follow, actor: me, target_actor: old, accepted: true)

      ProcessAccountMoveJob.perform_now(old.id, me.ap_id)

      expect(moved_of(old)).to include('id' => me.id.to_s)
      expect(Follow.exists?(actor: me, target_actor: me)).to be false
      expect(Follow.exists?(actor: me, target_actor: old)).to be true
    end

    it 'does not move to the account of this server when it does not list the old one' do
      ProcessAccountMoveJob.perform_now(old.id, me.ap_id)

      expect(moved_of(old)).to be_nil
    end
  end

  it 'does not show the new account of a suspended account' do
    old.update!(moved_to_actor_id: target.id, suspended: true)

    expect(moved_of(old)).to be_nil
  end

  # タイムラインなど、先読みをするページでも、引っ越し先の最後の投稿の日を出す
  it 'shows the last post date of the new account in a timeline' do
    old.update_column(:moved_to_actor_id, target.id)
    create(:follow, actor: me, target_actor: old, accepted: true)
    create(:activity_pub_object, :note, actor: target, local: false, ap_id: "#{new_uri}/statuses/1", published_at: 2.days.ago)
    post_by_old = create(:activity_pub_object, :note, actor: old, local: false, ap_id: "#{old_uri}/statuses/1")

    get "/api/v1/accounts/#{old.id}/statuses", headers: auth

    expect(response).to have_http_status(:ok)
    status = response.parsed_body.find { |item| item['id'] == post_by_old.id.to_s }
    expect(status['account']['moved']).to include('id' => target.id.to_s, 'last_status_at' => 2.days.ago.to_date.iso8601)
  end

  describe 'movedTo in the profile of the old account' do
    it 'shows the new account once it lists the old one as an alias' do
      target
      perform_enqueued_jobs(only: CheckAccountMovedToJob) { deliver_profile(old_document('movedTo' => new_uri)) }

      expect(moved_of(old)).to include('id' => target.id.to_s)
    end

    it 'does not move to a suspended account' do
      target.update!(suspended: true)
      perform_enqueued_jobs(only: CheckAccountMovedToJob) { deliver_profile(old_document('movedTo' => new_uri)) }

      expect(moved_of(old)).to be_nil
    end

    it 'does not trust a movedTo whose account does not list the old one' do
      target.update!(raw_data: { 'type' => 'Person', 'alsoKnownAs' => ['https://someone.example/users/else'] }.to_json)
      perform_enqueued_jobs(only: CheckAccountMovedToJob) { deliver_profile(old_document('movedTo' => new_uri)) }

      expect(moved_of(old)).to be_nil
    end

    it 'forgets the new account when the profile no longer names it' do
      old.update_column(:moved_to_actor_id, target.id)

      deliver_profile(old_document)

      expect(moved_of(old)).to be_nil
    end

    it 'keeps the new account while the profile names it' do
      old.update_column(:moved_to_actor_id, target.id)

      deliver_profile(old_document('movedTo' => new_uri))

      expect(moved_of(old)).to include('id' => target.id.to_s)
    end
  end
end
