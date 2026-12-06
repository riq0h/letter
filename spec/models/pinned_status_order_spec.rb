# frozen_string_literal: true

require 'rails_helper'

# 固定した投稿の並び。後から固定したものほど前に出る(Mastodonと同じ)
RSpec.describe PinnedStatus do
  let(:owner) { create(:actor, local: true) }

  def note(actor = owner)
    create(:activity_pub_object, :note, *(actor.local? ? [] : [:remote]), actor: actor)
  end

  it 'puts a newly pinned post in front of the earlier ones' do
    first, second, third = Array.new(3) { note }
    [first, second, third].each { |status| owner.pinned_statuses.create!(object: status) }

    expect(owner.pinned_statuses.ordered.map(&:object_id)).to eq([third.id, second.id, first.id])
    expect(owner.pinned_statuses.pluck(:position).uniq.size).to eq(3)
  end

  it 'shows pins that share a position newest first' do
    older = owner.pinned_statuses.create!(object: note, position: 0, created_at: 2.days.ago)
    newer = owner.pinned_statuses.create!(object: note, position: 0, created_at: 1.day.ago)

    expect(owner.pinned_statuses.ordered.to_a).to eq([newer, older])
  end

  it 'keeps the order of a remote featured collection, also for pins that were already known' do
    remote = create(:actor, :remote, featured_url: 'https://remote.example/users/someone/featured')
    notes = Array.new(3) { note(remote) }
    described_class.create!(actor: remote, object: notes[2], position: 5)
    fetcher = FeaturedCollectionFetcher.new
    allow(fetcher).to receive(:fetch_item_uris).and_return(notes.map(&:ap_id))
    allow(fetcher).to receive(:resolve_pinned_status) { |_actor, uri| notes.find { |n| n.ap_id == uri } }

    fetcher.sync(remote)

    expect(remote.pinned_statuses.ordered.map(&:object_id)).to eq(notes.map(&:id))
  end
end
