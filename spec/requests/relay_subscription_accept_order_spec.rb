# frozen_string_literal: true

require 'rails_helper'

# リレーへの購読の申し込み。リレーは申し込み(Follow)を受け取るとすぐに承認(Accept)を返すことがあり、
# それがこちらの送信の終わる前に届いても、購読を始める
RSpec.describe 'Subscribing to a relay', type: :request do
  let(:relay_actor_uri) { 'https://relay.example.com/actor' }
  let(:relay) { create(:relay, inbox_url: 'https://relay.example.com/inbox') }
  let(:sender) { instance_double(ActivitySender) }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{relay_actor_uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  before do
    create(:actor)
    create(:actor, :remote, domain: 'relay.example.com', ap_id: relay_actor_uri)
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow_any_instance_of(RelayFollowService).to receive(:fetch_activitypub_object)
      .and_return({ 'id' => relay_actor_uri, 'type' => 'Application' })
  end

  def relay_activity(type, object, actor: relay_actor_uri)
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{actor}/activities/#{SecureRandom.hex(4)}",
      'type' => type, 'actor' => actor, 'object' => object }.to_json
  end

  # Followを送っている間に、リレーの承認が共有inboxに届く
  def accept_arrives_while_sending(result)
    allow(sender).to receive(:send_activity) do |activity:, **|
      post '/inbox', params: relay_activity('Accept', activity), headers: headers
      result
    end
  end

  it 'starts the subscription when the Accept arrives before the delivery of the Follow returns' do
    accept_arrives_while_sending({ success: true, code: 202 })

    expect(RelayFollowService.new.call(relay)).to be(true)

    expect(relay.reload).to be_accepted
    expect(relay.follow_activity_id).to be_present
  end

  it 'keeps a subscription the relay accepted even when the delivery reports a failure, and reports it as started' do
    accept_arrives_while_sending({ success: false, error: 'Read timeout' })

    expect(RelayFollowService.new.call(relay)).to be(true)

    expect(relay.reload).to be_accepted
    expect(relay.last_error).to be_nil
  end

  it 'goes back to the state before the request when the Follow cannot be delivered, so it can be asked again' do
    relay.update!(state: 'rejected')
    allow(sender).to receive(:send_activity).and_return({ success: false, error: 'HTTP 503' })

    expect(RelayFollowService.new.call(relay)).to be(false)

    expect(relay.reload).to be_rejected
    expect(relay.follow_activity_id).to be_nil
    expect(relay.last_error).to eq('HTTP 503')
  end

  it 'does not send a Follow it could not record, and leaves the relay ready to be asked again' do
    allow(sender).to receive(:send_activity)
    # 承認待ちにする保存だけが、値を入れた後の書き込みで失敗する
    saves = 0
    allow(relay).to receive(:save!).and_wrap_original do |original, *args, **options|
      saves += 1
      raise ActiveRecord::StatementInvalid, 'database is locked' if saves == 1

      original.call(*args, **options)
    end

    expect(RelayFollowService.new.call(relay)).to be(false)

    expect(sender).not_to have_received(:send_activity)
    expect(relay.reload).to be_idle
    expect(relay.follow_activity_id).to be_nil
    expect(relay.last_error).to eq('database is locked')
  end

  # Createをそのまま転送してくるリレーは、Announceを送ってこない。転送が届くなら購読は成り立っている
  it 'starts a pending subscription when the relay passes on a post of someone else' do
    relay.update!(state: 'pending', follow_activity_id: 'https://test.example.com/users/admin#follows/relay/1',
                  actor_uri: relay_actor_uri)
    author = create(:actor, :remote, domain: 'origin.example', ap_id: 'https://origin.example/users/alice')
    note = { 'id' => 'https://origin.example/notes/1', 'type' => 'Note', 'attributedTo' => author.ap_id,
             'content' => '<p>passed on by the relay</p>', 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }

    post '/inbox', params: relay_activity('Create', note, actor: author.ap_id), headers: headers

    expect(response).to have_http_status(:accepted)
    expect(relay.reload).to be_accepted
  end
end
