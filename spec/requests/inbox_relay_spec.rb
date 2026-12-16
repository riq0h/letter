# frozen_string_literal: true

require 'rails_helper'

# 購読しているリレーから届く活動。リレーは共有inboxにも個人のinboxにも送ってくる
RSpec.describe 'Activities from a subscribed relay', type: :request do
  include ActiveJob::TestHelper

  let(:relay_actor_uri) { 'https://relay.example.com/actor' }
  let(:follow_id) { 'https://test.example.com/users/admin#follows/relay/0123' }
  let!(:relay) do
    create(:relay, :pending, inbox_url: 'https://relay.example.com/inbox', follow_activity_id: follow_id)
  end
  let!(:local_actor) { create(:actor) }
  let(:author) { create(:actor, :remote, domain: 'origin.example', ap_id: 'https://origin.example/users/alice') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:headers) do
    { 'Content-Type' => 'application/activity+json',
      'Signature' => %(keyId="#{relay_actor_uri}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x") }
  end

  before do
    create(:actor, :remote, domain: 'relay.example.com', ap_id: relay_actor_uri)
    allow(HttpSignatureVerifier).to receive(:new).and_return(verifier)
  end

  def activity(type, object, actor: relay_actor_uri)
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{actor}/activities/#{SecureRandom.hex(4)}",
      'type' => type, 'actor' => actor, 'object' => object }.to_json
  end

  def embedded_follow
    { 'id' => follow_id, 'type' => 'Follow', 'actor' => local_actor.ap_id,
      'object' => 'https://www.w3.org/ns/activitystreams#Public' }
  end

  %w[/inbox personal].each do |inbox|
    context "when delivered to #{inbox == '/inbox' ? 'the shared inbox' : 'the personal inbox'}" do
      let(:path) { inbox == '/inbox' ? '/inbox' : "/users/#{local_actor.username}/inbox" }

      it 'starts the subscription when the relay accepts the Follow it embeds' do
        post path, params: activity('Accept', embedded_follow), headers: headers

        expect(response).to have_http_status(:accepted)
        expect(relay.reload).to be_accepted
      end

      it 'records a rejection' do
        post path, params: activity('Reject', follow_id), headers: headers

        expect(relay.reload).to be_rejected
        expect(relay.follow_activity_id).to be_nil
        expect(Announcement.pluck(:content)).to contain_exactly(a_string_including('relay.example.com が購読の申し込みを断りました'))
      end

      it 'fetches a relayed post from its origin instead of trusting the relay' do
        expect do
          post path, params: activity('Announce', 'https://origin.example/notes/1'), headers: headers
        end.to have_enqueued_job(FetchForwardedObjectJob).with('https://origin.example/notes/1', nil, relay.id)

        expect(relay.reload).to be_accepted
      end

      it 'treats a post the relay passes on for its author like a forwarded one' do
        note = { 'id' => 'https://origin.example/notes/2', 'type' => 'Note', 'attributedTo' => author.ap_id,
                 'content' => '<p>written by the relay</p>', 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }

        expect do
          post path, params: activity('Create', note, actor: author.ap_id), headers: headers
        end.to have_enqueued_job(FetchForwardedObjectJob).with(note['id'], author.ap_id, relay.id)

        expect(ActivityPubObject.exists?(ap_id: note['id'])).to be(false)
      end

      it 'imports the post a relayed boost points to, without recording the boost itself' do
        booster = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/bob')

        expect do
          post path, params: activity('Announce', 'https://origin.example/notes/4', actor: booster.ap_id), headers: headers
        end.to have_enqueued_job(FetchForwardedObjectJob).with('https://origin.example/notes/4', nil, relay.id)

        expect(Reblog.where(actor: booster)).to be_empty
      end

      it 'does not delete a post on the word of the relay, but checks it at its origin' do
        status = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/3')

        expect do
          post path, params: activity('Delete', status.ap_id, actor: author.ap_id), headers: headers
        end.to have_enqueued_job(ApplyForwardedChangeJob).with('Delete', status.ap_id, author.ap_id)

        expect(response).to have_http_status(:accepted)
        expect(ActivityPubObject.exists?(status.id)).to be(true)
      end

      context 'when the relay is set to send only' do
        let(:note) do
          { 'id' => 'https://origin.example/notes/5', 'type' => 'Note', 'attributedTo' => author.ap_id,
            'content' => '<p>hello</p>', 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }
        end

        before { relay.update!(direction: 'broadcast') }

        it 'does not fetch a post the relay announces, though the subscription is confirmed' do
          expect do
            post path, params: activity('Announce', 'https://origin.example/notes/1'), headers: headers
          end.not_to have_enqueued_job(FetchForwardedObjectJob)

          expect(response).to have_http_status(:accepted)
          expect(relay.reload).to be_accepted
        end

        it 'does not fetch a post the relay passes on for an author nobody here follows' do
          expect do
            post path, params: activity('Create', note, actor: author.ap_id), headers: headers
          end.not_to have_enqueued_job(FetchForwardedObjectJob)

          expect(response).to have_http_status(:accepted)
        end

        it 'notes a dropped post in the log once' do
          allow(Rails.logger).to receive(:info).and_call_original

          post path, params: activity('Create', note, actor: author.ap_id), headers: headers

          expect(Rails.logger).to have_received(:info).with(a_string_including('Ignored', note['id'])).once
        end

        it 'does not fetch the post a relayed boost points to' do
          booster = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/bob')

          expect do
            post path, params: activity('Announce', 'https://origin.example/notes/4', actor: booster.ap_id), headers: headers
          end.not_to have_enqueued_job(FetchForwardedObjectJob)

          expect(response).to have_http_status(:accepted)
        end

        it 'still fetches a post of a followed author, as one forwarded by any other server' do
          create(:follow, :accepted, actor: local_actor, target_actor: author)

          expect do
            post path, params: activity('Create', note, actor: author.ap_id), headers: headers
          end.to have_enqueued_job(FetchForwardedObjectJob).with(note['id'], author.ap_id, nil)
        end

        it 'still fetches a post that mentions someone here' do
          mentioning = note.merge('cc' => [local_actor.ap_id])

          expect do
            post path, params: activity('Create', mentioning, actor: author.ap_id), headers: headers
          end.to have_enqueued_job(FetchForwardedObjectJob).with(note['id'], author.ap_id, nil)
        end

        it 'still fetches a reply to a post written here, from an author not known here' do
          parent = create(:activity_pub_object, actor: local_actor, local: true)
          stranger_uri = 'https://faraway.example/users/carol'
          reply = { 'id' => 'https://faraway.example/notes/9', 'type' => 'Note', 'attributedTo' => stranger_uri,
                    'content' => '<p>reply</p>', 'inReplyTo' => parent.ap_id,
                    'to' => ['https://www.w3.org/ns/activitystreams#Public'] }

          expect do
            post path, params: activity('Create', reply, actor: stranger_uri), headers: headers
          end.to have_enqueued_job(FetchForwardedObjectJob).with(reply['id'], stranger_uri, nil)
        end

        it 'still fetches a post quoting a post written here, from an author not known here' do
          quoted = create(:activity_pub_object, actor: local_actor, local: true)
          stranger_uri = 'https://faraway.example/users/carol'
          quoting = { 'id' => 'https://faraway.example/notes/10', 'type' => 'Note', 'attributedTo' => stranger_uri,
                      'content' => '<p>quote</p>', 'quote' => quoted.ap_id,
                      'to' => ['https://www.w3.org/ns/activitystreams#Public'] }

          expect do
            post path, params: activity('Create', quoting, actor: stranger_uri), headers: headers
          end.to have_enqueued_job(FetchForwardedObjectJob).with(quoting['id'], stranger_uri, nil)
        end

        it 'fetches a post passed on only by its URL, to judge it by what its origin returns' do
          expect do
            post path, params: activity('Create', note['id'], actor: author.ap_id), headers: headers
          end.to have_enqueued_job(FetchForwardedObjectJob).with(note['id'], author.ap_id, nil)
        end

        it 'still checks a relayed deletion of a post held here at its origin' do
          status = create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/3')

          expect do
            post path, params: activity('Delete', status.ap_id, actor: author.ap_id), headers: headers
          end.to have_enqueued_job(ApplyForwardedChangeJob).with('Delete', status.ap_id, author.ap_id)
        end
      end
    end
  end

  # 断られたというお知らせは、申し込み直したら取り下げる。申し込みを送れずに断られたままへ戻ったら、出し直す
  describe 'the announcement about a rejection' do
    let(:sender) { instance_double(ActivitySender) }

    before do
      allow(ActivitySender).to receive(:new).and_return(sender)
      allow_any_instance_of(RelayFollowService).to receive(:fetch_activitypub_object)
        .and_return({ 'id' => relay_actor_uri, 'type' => 'Application' })
      post '/inbox', params: activity('Reject', follow_id), headers: headers
    end

    it 'is taken back when the relay is asked again' do
      allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })

      expect(RelayFollowService.new.call(relay.reload)).to be(true)

      expect(Announcement.count).to eq(0)
    end

    it 'comes back when the request to the relay cannot be sent' do
      allow(sender).to receive(:send_activity).and_return({ success: false, code: 503, error: '503 - unavailable' })

      expect(RelayFollowService.new.call(relay.reload)).to be(false)

      expect(relay.reload).to be_rejected
      expect(Announcement.pluck(:content)).to contain_exactly(a_string_including('relay.example.com が購読の申し込みを断りました'))
    end
  end
end
