# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusContextQuery do
  let(:viewer) { create(:actor) }
  let(:alice) { create(:actor, :remote) }
  let(:bob) { create(:actor, :remote) }

  def post_by(actor, reply_to: nil, visibility: 'public')
    create(:activity_pub_object, :note, actor: actor, visibility: visibility, in_reply_to_ap_id: reply_to&.ap_id)
  end

  def reply_chain(first, count, actor: alice)
    (1..count).reduce([first]) { |chain, _| chain << post_by(actor, reply_to: chain.last) }
  end

  describe '#descendants' do
    it 'puts the replies to each post right after it, the older replies first' do
      root = post_by(alice)
      first = post_by(bob, reply_to: root)
      second = post_by(bob, reply_to: root)
      first_reply = post_by(alice, reply_to: first)

      expect(described_class.new(root, viewer).descendants).to eq([first, first_reply, second])
    end

    it 'moves the replies authors made to themselves to the front, keeping their order' do
      root = post_by(alice)
      other = post_by(bob, reply_to: root)
      other_reply = post_by(alice, reply_to: other)
      continuation = post_by(alice, reply_to: root)
      next_part = post_by(alice, reply_to: continuation)

      expect(described_class.new(root, viewer).descendants).to eq([continuation, next_part, other, other_reply])
    end

    it 'keeps the replies that come first when there are more than the limit' do
      stub_const("#{described_class}::DESCENDANTS_LIMIT", 3)
      root = post_by(alice)
      first = post_by(bob, reply_to: root)
      first_reply = post_by(alice, reply_to: first)
      second = post_by(bob, reply_to: root)
      post_by(bob, reply_to: root)

      expect(described_class.new(root, nil).descendants).to eq([first, first_reply, second])
    end

    it 'stops at the depth limit for logged-out viewers only' do
      stub_const("#{described_class}::DESCENDANTS_DEPTH_LIMIT", 2)
      chain = reply_chain(post_by(alice), 4)

      expect(described_class.new(chain.first, nil).descendants).to eq(chain[1..2])
      expect(described_class.new(chain.first, viewer).descendants).to eq(chain[1..])
    end

    it 'does not return the post itself when it replies to itself' do
      root = post_by(alice)
      root.update_column(:in_reply_to_ap_id, root.ap_id)
      reply = post_by(bob, reply_to: root)

      query = described_class.new(root, viewer)
      expect(query.descendants).to eq([reply])
      expect(query.ancestors).to eq([])
    end
  end

  describe '#ancestors' do
    it 'keeps the nearest ancestors when there are more than the limit' do
      stub_const("#{described_class}::ANCESTORS_LIMIT", 2)
      chain = reply_chain(post_by(alice), 4)

      expect(described_class.new(chain.last, nil).ancestors).to eq(chain[2..3])
      expect(described_class.new(chain.last, viewer).ancestors).to eq(chain[0..3])
    end

    it 'stops where the replies loop back' do
      first = post_by(alice)
      second = post_by(bob, reply_to: first)
      third = post_by(alice, reply_to: second)
      first.update_column(:in_reply_to_ap_id, second.ap_id)

      expect(described_class.new(third, viewer).ancestors).to eq([first, second])
    end

    it 'skips a hidden post and keeps going to the root' do
      root = post_by(alice)
      hidden = post_by(bob, reply_to: root, visibility: 'private')
      reply = post_by(alice, reply_to: hidden)

      expect(described_class.new(reply, viewer).ancestors).to eq([root])
    end
  end

  describe 'visibility' do
    let(:root) { post_by(viewer) }

    it 'leaves out posts by accounts that block the viewer' do
      create(:block, actor: bob, target_actor: viewer)
      post_by(bob, reply_to: root)

      expect(described_class.new(root, viewer).descendants).to eq([])
    end

    it 'shows direct messages and followers-only posts that mention the viewer' do
      mentioning = [post_by(alice, reply_to: root, visibility: 'direct'), post_by(bob, reply_to: root, visibility: 'private')]
      mentioning.each { |status| Mention.create!(object: status, actor: viewer) }
      post_by(alice, reply_to: root, visibility: 'direct')

      expect(described_class.new(root, viewer).descendants).to eq(mentioning)
    end

    it "always shows the viewer's own posts" do
      own = post_by(viewer, reply_to: root, visibility: 'direct')

      expect(described_class.new(root, viewer).descendants).to eq([own])
    end
  end
end
