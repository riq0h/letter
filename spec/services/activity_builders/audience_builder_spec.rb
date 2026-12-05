# frozen_string_literal: true

require 'rails_helper'

# 投稿の宛先(to/cc)。メンションした相手は、DM以外でもccに入れる(Mastodonの TagManager と同じ)
RSpec.describe ActivityBuilders::AudienceBuilder do
  let(:author) { create(:actor) }
  let(:friend) { create(:actor, :remote) }
  let(:group) do
    create(:actor, :remote, actor_type: 'Group', ap_id: 'https://groups.example/users/club',
                            followers_url: 'https://groups.example/users/club/followers')
  end
  let(:public_collection) { 'https://www.w3.org/ns/activitystreams#Public' }

  def status_with_mentions(visibility, *actors)
    create(:activity_pub_object, :note, actor: author, local: true, visibility: visibility).tap do |status|
      actors.each { |actor| Mention.create!(object: status, actor: actor) }
    end
  end

  def audience(status)
    builder = described_class.new(status)
    { to: builder.build(:to), cc: builder.build(:cc) }
  end

  it 'addresses a public post to everyone, and its followers and mentioned accounts as cc' do
    expect(audience(status_with_mentions('public', friend))).to eq(
      to: [public_collection], cc: [author.followers_url, friend.ap_id]
    )
  end

  it 'adds the mentioned accounts to the cc of an unlisted post' do
    expect(audience(status_with_mentions('unlisted', friend))).to eq(
      to: [author.followers_url], cc: [public_collection, friend.ap_id]
    )
  end

  it 'adds the mentioned accounts to the cc of a followers-only post' do
    expect(audience(status_with_mentions('private', friend))).to eq(to: [author.followers_url], cc: [friend.ap_id])
  end

  it 'addresses a direct message to the mentioned accounts only' do
    expect(audience(status_with_mentions('direct', friend))).to eq(to: [friend.ap_id], cc: [])
  end

  it 'also addresses the followers of a mentioned group' do
    expect(audience(status_with_mentions('public', group))[:cc]).to eq(
      [author.followers_url, group.ap_id, 'https://groups.example/users/club/followers']
    )
  end
end
