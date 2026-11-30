# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProcessQuoteRequestJob do
  let(:owner) { create(:actor) }
  let(:quoted) { create(:activity_pub_object, actor: owner) }
  let(:requester) { create(:actor, :remote) }
  let(:quoting_uri) { "https://remote.example.com/users/#{requester.username}/statuses/1" }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }

  def quoting_note(quote: quoted.ap_id)
    { 'id' => quoting_uri, 'type' => 'Note', 'attributedTo' => requester.ap_id, 'content' => '<p>quoting</p>',
      'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
      'quote' => quote }.compact
  end

  def request(instrument: quoting_uri)
    { 'id' => "#{requester.ap_id}/quote_requests/1", 'type' => 'QuoteRequest',
      'actor' => requester.ap_id, 'object' => quoted.ap_id, 'instrument' => instrument }
  end

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) { |**args| sent << args and { success: true, code: 202 } }
    allow(ActivityPubHttpClient).to receive(:fetch_verified).with(quoting_uri, signing_actor: owner).and_return(quoting_note)
  end

  it 'accepts the request with an authorization the quoting server can verify' do
    described_class.perform_now(request, requester.id)

    expect(sent.size).to eq(1)
    payload = sent.first[:activity]
    expect(sent.first[:target_inbox]).to eq(requester.inbox_url)
    expect(payload).to include('type' => 'Accept', 'actor' => owner.ap_id)
    expect(payload['object']).to include('id' => request['id'], 'type' => 'QuoteRequest', 'instrument' => quoting_uri)

    authorization = QuoteAuthorization.find_by!(ap_id: payload['result'])
    expect(authorization.to_activitypub).to include('attributedTo' => owner.ap_id, 'interactingObject' => quoting_uri,
                                                    'interactionTarget' => quoted.ap_id)
  end

  it 'sends the answer again later when the requesting server is temporarily down' do
    allow(sender).to receive(:send_activity).and_return({ success: false, code: 503, error: '503 - unavailable' })

    expect { described_class.perform_now(request, requester.id) }
      .to have_enqueued_job(RedeliverActivityJob)
      .with(hash_including('type' => 'Accept'), requester.inbox_url, owner.id, 1)
  end

  it 'accepts the request when the quoting post arrives and records the quote at the same moment' do
    quoting = create(:activity_pub_object, :remote, actor: requester, ap_id: quoting_uri,
                                                    raw_data: quoting_note.to_json)
    # 引用した投稿(Create)の処理が、こちらの確認と記録の間に同じ引用を記録する
    allow(QuotePost).to receive(:create!).and_wrap_original do |original, *args, **kwargs|
      original.call(*args, **kwargs) if QuotePost.none?
      original.call(*args, **kwargs)
    end

    described_class.perform_now(request, requester.id)

    expect(sent.first[:activity]).to include('type' => 'Accept')
    expect(QuotePost.where(object: quoting, quoted_object: quoted).count).to eq(1)
  end

  it 'uses the quoting post embedded in the request when it cannot be fetched' do
    allow(ActivityPubHttpClient).to receive(:fetch_verified).with(quoting_uri, signing_actor: owner).and_return(nil)

    described_class.perform_now(request(instrument: quoting_note), requester.id)

    expect(sent.first[:activity]['type']).to eq('Accept')
    expect(ActivityPubObject.find_by(ap_id: quoting_uri).actor).to eq(requester)
  end

  it 'rejects a request to quote a followers-only post' do
    quoted.update!(visibility: 'private')

    described_class.perform_now(request, requester.id)

    expect(sent.first[:activity]).to include('type' => 'Reject')
    expect(QuoteAuthorization.count).to eq(0)
  end

  it 'rejects a request from a blocked account' do
    Block.create!(actor: owner, target_actor: requester)

    described_class.perform_now(request, requester.id)

    expect(sent.first[:activity]).to include('type' => 'Reject')
  end

  it 'rejects a request to quote a post nobody else may quote' do
    quoted.update!(quote_policy: 'nobody')

    described_class.perform_now(request, requester.id)

    expect(sent.first[:activity]).to include('type' => 'Reject')
  end

  it 'accepts a request to quote a followers policy only from a follower' do
    quoted.update!(quote_policy: 'followers')
    described_class.perform_now(request, requester.id)
    expect(sent.last[:activity]).to include('type' => 'Reject')

    create(:follow, actor: requester, target_actor: owner, accepted: true)
    described_class.perform_now(request, requester.id)
    expect(sent.last[:activity]).to include('type' => 'Accept')
  end

  it 'does not answer when the post does not actually quote the target' do
    allow(ActivityPubHttpClient).to receive(:fetch_verified).with(quoting_uri, signing_actor: owner)
                                                            .and_return(quoting_note(quote: nil))

    described_class.perform_now(request, requester.id)

    expect(sent).to be_empty
  end

  it 'does not answer for a post that is not ours' do
    remote_post = create(:activity_pub_object, :remote, actor: create(:actor, :remote))

    described_class.perform_now(request.merge('object' => remote_post.ap_id), requester.id)

    expect(sent).to be_empty
  end
end
