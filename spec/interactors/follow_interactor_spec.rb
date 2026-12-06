# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FollowInteractor do
  let(:actor) { create(:actor) }
  let(:target_actor) { create(:actor) }
  let(:remote_actor) do
    create(:actor, :remote,
           domain: 'example.com',
           local: false,
           ap_id: 'https://example.com/users/remote',
           inbox_url: 'https://example.com/users/remote/inbox',
           outbox_url: 'https://example.com/users/remote/outbox',
           public_key: 'test-public-key')
  end

  describe '.follow' do
    it 'returns existing follow if already following' do
      existing_follow = create(:follow, actor: actor, target_actor: target_actor)

      result = described_class.follow(actor, target_actor)

      expect(result).to be_success
      expect(result.follow).to eq(existing_follow)
    end

    it 'follows a remote actor' do
      allow(SendFollowJob).to receive(:perform_later)

      result = described_class.follow(actor, remote_actor)

      expect(result).to be_success
      expect(result.follow.accepted).to be(false) # Remote follows start as pending
      expect(SendFollowJob).to have_received(:perform_later).at_least(:once)
    end

    it 'returns failure when target actor not found' do
      result = described_class.follow(actor, 'nonexistent@example.com')

      expect(result).to be_failure
      expect(result.error).to eq('Target actor not found')
    end

    context 'when following by acct format' do
      it 'finds the known remote account and follows it' do
        known = create(:actor, :remote, username: 'testuser', domain: 'example.com')

        result = described_class.follow(actor, 'testuser@example.com')

        expect(result).to be_success
        expect(result.follow.target_actor).to eq(known)
        expect(Follow.exists?(actor: actor, target_actor: known)).to be(true)
      end
    end
  end

  describe '#follow' do
    subject(:interactor) { described_class.new(actor) }

    it 'creates follow with correct attributes for local actor' do
      result = interactor.follow(target_actor)

      expect(result).to be_success
      follow = result.follow
      expect(follow.actor).to eq(actor)
      expect(follow.target_actor).to eq(target_actor)
      expect(follow.accepted).to be(true) # Local follows are auto-accepted
      expect(follow.ap_id).to include('#follows/')
    end

    context 'when actor requires manual approval' do
      let(:manual_approval_actor) { create(:actor, manually_approves_followers: true, local: true) }

      it 'creates follow with pending status' do
        result = interactor.follow(manual_approval_actor)

        expect(result).to be_success
        follow = result.follow
        expect(follow.accepted).to be(false)
        expect(follow.accepted_at).to be_nil
      end
    end
  end
end
