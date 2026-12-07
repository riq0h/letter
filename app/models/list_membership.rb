# frozen_string_literal: true

class ListMembership < ApplicationRecord
  belongs_to :list
  belongs_to :actor

  validates :list_id, uniqueness: { scope: :actor_id }

  # リストの持ち主がフォローもフォローリクエストもしていないメンバーの所属。持ち主自身は含めない
  # (自分はフォローなしでリストに入れられる)
  scope :without_follow, lambda {
    joins(:list)
      .where('list_memberships.actor_id != lists.actor_id')
      .where(<<~SQL.squish)
        NOT EXISTS (SELECT 1 FROM follows
                    WHERE follows.actor_id = lists.actor_id AND follows.target_actor_id = list_memberships.actor_id)
      SQL
  }
end
