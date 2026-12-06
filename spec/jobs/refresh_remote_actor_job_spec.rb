# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RefreshRemoteActorJob do
  it 'updates the stored profile of a remote actor from the document its server returns now' do
    actor = create(:actor, :remote, display_name: 'Old Name')
    document = JSON.parse(actor.raw_data.presence || '{}').merge(
      'id' => actor.ap_id, 'type' => 'Person', 'preferredUsername' => actor.username, 'name' => 'New Name',
      'inbox' => actor.inbox_url, 'outbox' => actor.outbox_url,
      'publicKey' => { 'id' => "#{actor.ap_id}#main-key", 'owner' => actor.ap_id, 'publicKeyPem' => actor.public_key }
    )
    allow_any_instance_of(ActorFetcher).to receive(:fetch_actor_data).and_return(document)
    allow_any_instance_of(ActorFetcher).to receive(:validate_url_for_ssrf!).and_return(true)

    described_class.perform_now(actor.id)

    expect(actor.reload.display_name).to eq('New Name')
  end

  it 'does nothing for a local actor' do
    local = create(:actor, local: true)
    allow(ActorFetcher).to receive(:new)

    described_class.perform_now(local.id)

    expect(ActorFetcher).not_to have_received(:new)
  end

  it 'does nothing when the actor is missing' do
    allow(ActorFetcher).to receive(:new)

    described_class.perform_now(-1)

    expect(ActorFetcher).not_to have_received(:new)
  end
end
