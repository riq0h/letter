# frozen_string_literal: true

require 'rails_helper'

# 取得した投稿(返信の取り込み・ブーストの対象・検索)も、受信した投稿と同じく、メンションされた人を全員記録する。
# ピン留めとして取り込んだ投稿では、知らないアカウントを取りに行かない
RSpec.describe Search::RemoteResolverService do
  include ActiveJob::TestHelper

  let(:service) { described_class.new }
  let!(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:bob) { create(:actor, :remote, username: 'bob', domain: 'other.example', ap_id: 'https://other.example/users/bob') }
  let(:unknown_uri) { 'https://far.example/users/carol' }

  def note(id, hrefs)
    { 'id' => id, 'type' => 'Note', 'attributedTo' => author.ap_id, 'content' => '<p>Hello</p>',
      'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
      'tag' => hrefs.map { |href| { 'type' => 'Mention', 'href' => href } } }
  end

  it 'records everyone a fetched post mentions, and resolves the unknown account later' do
    object = service.send(:create_remote_object, note('https://remote.example/notes/1', [bob.ap_id, owner.ap_id, unknown_uri]))

    expect(object.mentioned_actors).to contain_exactly(bob, owner)
    expect(ResolveMentionJob).to have_been_enqueued.with(object.id, unknown_uri)
  end

  describe 'notifications for the user of this server' do
    def fetch(id, published:, content: '<p>Hello</p>', hrefs: [owner.ap_id])
      service.send(:create_remote_object, note(id, hrefs).merge('published' => published.iso8601, 'content' => content))
    end

    it 'are not created for a fetched post older than 12 hours, though the mention is recorded' do
      old = fetch('https://remote.example/notes/3', published: 13.hours.ago)
      # tag が無く、本文の文字だけでこちらのユーザを指している投稿
      old_in_text = fetch('https://remote.example/notes/4', published: 2.days.ago, content: '<p>@owner hello</p>', hrefs: [])

      expect(old.mentioned_actors).to eq([owner])
      expect(old_in_text.mentioned_actors).to eq([owner])
      expect(Notification.where(account: owner)).to be_empty
    end

    it 'are created for a recent fetched post' do
      fetch('https://remote.example/notes/5', published: 11.hours.ago)

      expect(Notification.where(account: owner, notification_type: 'mention').count).to eq(1)
    end
  end

  it 'records only the known accounts of a post taken in as a pin' do
    object = service.send(:create_remote_object, note('https://remote.example/notes/2', [bob.ap_id, unknown_uri]),
                          is_pinned_only: true)

    expect(object.mentioned_actors).to contain_exactly(bob)
    expect(ResolveMentionJob).not_to have_been_enqueued
  end
end
