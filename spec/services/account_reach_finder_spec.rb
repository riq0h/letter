# frozen_string_literal: true

require 'rails_helper'

# 自分のプロフィールの更新(Update)を届ける先(MastodonのAccountReachFinderと同じ。範囲は約2倍の4日)
RSpec.describe AccountReachFinder do
  let(:me) { create(:actor) }

  def remote(name, domain)
    create(:actor, :remote, username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                            inbox_url: "https://#{domain}/users/#{name}/inbox")
  end

  def inboxes
    described_class.new(me).inboxes
  end

  it 'reaches followers, accounts mentioned in recent posts, accounts recently followed or asked to follow, and relays' do
    create(:follow, actor: remote('fan', 'followers.example'), target_actor: me, accepted: true)
    Mention.create!(object: create(:activity_pub_object, :direct, actor: me), actor: remote('pal', 'mentioned.example'))
    create(:follow, actor: me, target_actor: remote('star', 'followed.example'), accepted: true)
    create(:follow, actor: me, target_actor: remote('quiet', 'requested.example'), accepted: false)
    Relay.create!(inbox_url: 'https://relay.example/inbox', state: 'accepted')

    expect(inboxes).to contain_exactly('https://followers.example/users/fan/inbox', 'https://mentioned.example/users/pal/inbox',
                                       'https://followed.example/users/star/inbox', 'https://requested.example/users/quiet/inbox',
                                       'https://relay.example/inbox')
  end

  it 'leaves out accounts mentioned or followed before the last four days, and relays not subscribed' do
    old_post = create(:activity_pub_object, actor: me, published_at: 5.days.ago)
    Mention.create!(object: old_post, actor: remote('pal', 'mentioned.example'))
    create(:follow, actor: me, target_actor: remote('star', 'followed.example'), accepted: true, created_at: 5.days.ago)
    Relay.create!(inbox_url: 'https://relay.example/inbox', state: 'idle')

    expect(inboxes).to be_empty
  end

  it 'still reaches a follower whose follow is old' do
    create(:follow, actor: remote('fan', 'followers.example'), target_actor: me, accepted: true, created_at: 1.year.ago)

    expect(inboxes).to eq(['https://followers.example/users/fan/inbox'])
  end
end
