# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPubVerification, type: :controller do
  # テスト用のダミーコントローラ
  controller(ApplicationController) do
    include ActivityPubVerification # rubocop:disable RSpec/DescribedClass

    def test_action
      head :ok
    end
  end

  before do
    routes.draw { post 'test_action' => 'anonymous#test_action' }
  end

  let(:signature_template) do
    'keyId="%<key_id>s",algorithm="rsa-sha256",headers="(request-target) host date digest",signature="abc123"'
  end

  describe '#verify_signature' do
    let(:actor_uri) { 'https://remote.example.com/users/alice' }
    let(:forwarder_uri) { 'https://forwarder.example.com/users/bob' }
    let(:verifier) { instance_double(HttpSignatureVerifier) }

    before do
      controller.instance_variable_set(:@activity, {
                                         '@context' => 'https://www.w3.org/ns/activitystreams',
                                         'type' => 'Create',
                                         'actor' => actor_uri
                                       })
      controller.instance_variable_set(:@raw_body, '{}')
      allow(controller).to receive_messages(create_signature_verifier: verifier, relay_activity?: false)
    end

    context 'when keyId matches actor (normal activity)' do
      before do
        request.headers['Signature'] = format(signature_template, key_id: "#{actor_uri}#main-key")
        allow(verifier).to receive(:verify!).with(actor_uri).and_return(true)
      end

      it 'performs normal signature verification' do
        controller.send(:verify_signature)
        expect(verifier).to have_received(:verify!).with(actor_uri)
      end
    end

    context 'when keyId differs from actor (forwarded activity) and signature is valid' do
      before do
        request.headers['Signature'] = format(signature_template, key_id: "#{forwarder_uri}#main-key")
        allow(verifier).to receive(:verify!).with(forwarder_uri).and_return(true)
      end

      it 'verifies only the forwarder and marks the activity as forwarded (not as the actor itself)' do
        expect { controller.send(:verify_signature) }.not_to raise_error
        expect(verifier).to have_received(:verify!).with(forwarder_uri)
        expect(controller.instance_variable_get(:@forwarded_by)).to eq(forwarder_uri)
      end
    end

    context 'when keyId differs from actor (forwarded activity) and signature is invalid' do
      before do
        request.headers['Signature'] = format(signature_template, key_id: "#{forwarder_uri}#main-key")
        allow(verifier).to receive(:verify!).with(forwarder_uri).and_return(false)
      end

      it 'raises SignatureError' do
        expect { controller.send(:verify_signature) }.to raise_error(
          ActivityPub::SignatureError, 'Forwarded activity signature verification failed'
        )
      end
    end

    context 'when an RFC9421 signature names the key of a forwarder' do
      before do
        request.headers['Signature-Input'] =
          %(sig1=("@method" "@target-uri" "content-digest");created=#{Time.current.to_i};keyid="#{forwarder_uri}#main-key")
        request.headers['Signature'] = 'sig1=:abc123:'
        allow(verifier).to receive(:verify!).and_return(true)
      end

      it 'verifies the forwarder, not the actor, and marks the activity as forwarded' do
        controller.send(:verify_signature)

        expect(verifier).to have_received(:verify!).with(forwarder_uri)
        expect(verifier).not_to have_received(:verify!).with(actor_uri)
        expect(controller.instance_variable_get(:@forwarded_by)).to eq(forwarder_uri)
      end
    end

    context 'when an RFC9421 signature names the key of the actor' do
      before do
        request.headers['Signature-Input'] =
          %(sig1=("@method" "@target-uri" "content-digest");created=#{Time.current.to_i};keyid="#{actor_uri}#main-key")
        request.headers['Signature'] = 'sig1=:abc123:'
        allow(verifier).to receive(:verify!).and_return(true)
      end

      it 'verifies the actor' do
        controller.send(:verify_signature)

        expect(verifier).to have_received(:verify!).with(actor_uri)
        expect(controller.instance_variable_get(:@forwarded_by)).to be_nil
      end
    end

    context 'when relay activity' do
      let(:relay_uri) { 'https://relay.example.com/actor' }

      before do
        allow(controller).to receive(:relay_activity?).and_return(true)
        request.headers['Signature'] = format(signature_template, key_id: "#{relay_uri}#main-key")
        allow(verifier).to receive(:verify!).with(relay_uri).and_return(true)
      end

      it 'verifies using relay actor URI' do
        controller.send(:verify_signature)
        expect(verifier).to have_received(:verify!).with(relay_uri)
      end
    end
  end

  describe '#check_json_ld_context' do
    def assign_context(ctx)
      controller.instance_variable_set(:@activity, { '@context' => ctx, 'type' => 'Create', 'actor' => 'x' })
    end

    it 'raises when @context is missing' do
      controller.instance_variable_set(:@activity, { 'type' => 'Create' })
      expect { controller.send(:check_json_ld_context) }.to raise_error(ActivityPub::ValidationError, /Missing @context/)
    end

    it 'accepts the ActivityStreams namespace (string or array) without warning' do
      allow(Rails.logger).to receive(:warn)
      assign_context('https://www.w3.org/ns/activitystreams')
      controller.send(:check_json_ld_context)
      assign_context(['https://www.w3.org/ns/activitystreams', { '@language' => 'und' }])
      controller.send(:check_json_ld_context)
      expect(Rails.logger).not_to have_received(:warn)
    end

    it 'accepts a litepub context (Pleroma/Akkoma) without warning' do
      allow(Rails.logger).to receive(:warn)
      assign_context(['https://pleroma.example/contexts/litepub-0.1.jsonld'])
      controller.send(:check_json_ld_context)
      expect(Rails.logger).not_to have_received(:warn)
    end

    it 'warns for an unknown context that is neither AS nor litepub' do
      allow(Rails.logger).to receive(:warn)
      assign_context(['https://example.com/unknown-context.jsonld'])
      controller.send(:check_json_ld_context)
      expect(Rails.logger).to have_received(:warn).with(/does not include ActivityStreams/)
    end
  end

  describe '#relay_activity?' do
    let(:relay_uri) { 'https://relay.example.com/actor' }

    before do
      Relay.create!(inbox_url: 'https://relay.example.com/inbox', actor_uri: relay_uri, state: 'accepted')
      controller.instance_variable_set(:@activity, { 'type' => 'Announce', 'actor' => 'https://remote.example.com/users/alice' })
    end

    it 'recognises the relay by the keyid of an RFC9421 signature' do
      request.headers['Signature-Input'] =
        %(sig1=("@method" "@target-uri" "content-digest");created=#{Time.current.to_i};keyid="#{relay_uri}#main-key")
      request.headers['Signature'] = 'sig1=:abc123:'

      expect(controller.send(:relay_activity?)).to be true
    end

    it 'recognises the relay by the keyId of a draft signature' do
      request.headers['Signature'] = format(signature_template, key_id: "#{relay_uri}#main-key")

      expect(controller.send(:relay_activity?)).to be true
    end

    it 'does not take another signer for the relay' do
      request.headers['Signature'] = format(signature_template, key_id: 'https://other.example.com/actor#main-key')

      expect(controller.send(:relay_activity?)).to be false
    end
  end
end
