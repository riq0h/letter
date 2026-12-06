# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PrefetchRemoteAvatarJob do
  let(:actor) { create(:actor, :remote) }

  it 'runs the accessibility check (which enqueues a refresh when the URL is stale)' do
    processor = instance_double(ActorImageProcessor, check_remote_avatar: false)
    allow(ActorImageProcessor).to receive(:new).and_return(processor)

    described_class.perform_now(actor.id)

    expect(processor).to have_received(:check_remote_avatar)
  end

  it 'skips actors whose avatar is already attached' do
    allow(Actor).to receive(:find_by).and_return(actor)
    allow(actor.avatar).to receive(:attached?).and_return(true)
    allow(ActorImageProcessor).to receive(:new)

    described_class.perform_now(actor.id)

    expect(ActorImageProcessor).not_to have_received(:new)
  end

  it 'ignores missing or local actors' do
    expect { described_class.perform_now(-1) }.not_to raise_error
  end
end
