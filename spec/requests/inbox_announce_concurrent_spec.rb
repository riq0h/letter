# frozen_string_literal: true

require 'rails_helper'

# 同じブースト(Announce)がほぼ同時に2つ届くと、2つ目は存在の確認をすり抜けて、作成の検証で重複に当たる。
# 受け取り済みとして202を返す
RSpec.describe 'The same boost arriving twice at the same time', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  def announce(object_uri)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/statuses/#{SecureRandom.hex(4)}/activity",
                 'type' => 'Announce', 'actor' => remote.ap_id, 'object' => object_uri,
                 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json, headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  it 'accepts the second one of a boost of the own post without recording it again' do
    status = create(:activity_pub_object, actor: owner)
    Reblog.create!(actor: remote, object: status)
    # 1つ目がまだ確定していないときの2つ目: 存在の確認では見つからない
    allow(Reblog).to receive(:find_by).and_return(nil)

    announce(status.ap_id)

    expect(response).to have_http_status(:accepted)
    expect(Reblog.where(actor: remote, object: status).count).to eq(1)
  end

  it 'accepts the second one of a boost by a followed account' do
    create(:follow, actor: owner, target_actor: remote, accepted: true)
    status = create(:activity_pub_object, :remote, actor: create(:actor, :remote))
    Reblog.create!(actor: remote, object: status)
    allow(Reblog).to receive(:exists?).and_return(false)

    announce(status.ap_id)

    expect(response).to have_http_status(:accepted)
    expect(Reblog.where(actor: remote, object: status).count).to eq(1)
  end
end
