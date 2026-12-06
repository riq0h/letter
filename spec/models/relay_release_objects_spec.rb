# frozen_string_literal: true

require 'rails_helper'

# リレーから届いた投稿の印は、少しずつ別々の更新で外す(1回の更新で書き込みのロックを長く握らない)
RSpec.describe Relay do
  describe '#release_objects_in_batches' do
    let(:remote_actor) { create(:actor, :remote) }

    def post_from(relay)
      create(:activity_pub_object, :note, :remote, actor: remote_actor).tap { |post| post.update_column(:relay_id, relay.id) }
    end

    it 'clears the mark on the posts from the relay a few posts per update' do
      stub_const('Relay::RELEASE_BATCH_SIZE', 2)
      relay = create(:relay)
      posts = Array.new(5) { post_from(relay) }
      updates = []
      counter = ->(*, payload) { updates << payload[:sql] if payload[:sql].start_with?('UPDATE "objects"') }

      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { relay.release_objects_in_batches }

      expect(updates.size).to eq(3)
      expect(ActivityPubObject.where(id: posts.map(&:id)).pluck(:relay_id)).to eq([nil] * 5)
      expect(relay.activity_pub_objects).to be_empty
    end
  end
end
