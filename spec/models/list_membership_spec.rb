# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ListMembership do
  # lists:remove_unfollowed_members が消す対象
  describe '.without_follow' do
    let(:owner) { create(:actor) }
    let(:list) { create(:list, actor: owner) }

    def member!(account)
      create(:list_membership, list: list, actor: account)
    end

    it 'finds only the members the list owner neither follows nor has asked to follow' do
      followed = create(:actor, :remote)
      requested = create(:actor, :remote)
      unfollowed = create(:actor, :remote)
      follower_only = create(:actor, :remote)
      create(:follow, actor: owner, target_actor: followed, accepted: true)
      create(:follow, actor: owner, target_actor: requested, accepted: false)
      create(:follow, actor: follower_only, target_actor: owner, accepted: true)
      someone = create(:actor)
      create(:follow, actor: someone, target_actor: unfollowed, accepted: true)
      [owner, followed, requested].each { |account| member!(account) }
      stale = [unfollowed, follower_only].map { |account| member!(account) }

      expect(described_class.without_follow).to match_array(stale)
    end
  end
end
