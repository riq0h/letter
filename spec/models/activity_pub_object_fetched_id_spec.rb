# frozen_string_literal: true

require 'rails_helper'

# 他サーバから取得して取り込んだ投稿は、IDを投稿日時から作り、古いものは新着として配らない
# (Mastodonの Snowflake::Callbacks・within_realtime_window? と同じ)
RSpec.describe ActivityPubObject do
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:resolver) { Search::RemoteResolverService.new }

  def document(id, published:)
    { 'id' => id, 'type' => 'Note', 'attributedTo' => author.ap_id, 'content' => '<p>Hello</p>',
      'published' => published.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }
  end

  def fetch(id, published:)
    resolver.send(:create_remote_object, document(id, published: published))
  end

  # 受信した投稿は、フォローしている相手のものなど、こちらと関わりのあるものだけを保存する
  def deliver(id, published:)
    create(:follow, :accepted, actor: create(:actor, local: true), target_actor: author)
    CreateActivityOrganizer.call({ 'type' => 'Create', 'actor' => author.ap_id,
                                   'object' => document(id, published: published) }, author).object
  end

  describe 'the id of a fetched post' do
    it 'is made from the time the post was published' do
      published = 2.years.ago.change(usec: 0)

      old = fetch('https://remote.example/notes/old', published: published)

      expect(Letter::Snowflake.extract_timestamp(old.id)).to be_within(1.second).of(published)
    end

    it 'puts an old fetched post below newer posts in the timelines' do
      recent = create(:activity_pub_object, :remote, actor: author, published_at: 1.hour.ago)

      old = fetch('https://remote.example/notes/old', published: 2.years.ago)

      expect(described_class.where(id: [recent.id, old.id]).order(id: :desc).first).to eq(recent)
    end

    it 'is made from the current time when the published time is in the future' do
      future = fetch('https://remote.example/notes/future', published: 3.days.from_now)

      expect(Letter::Snowflake.extract_timestamp(future.id)).to be_within(1.minute).of(Time.current)
    end

    it 'is made again when it collides with an existing id' do
      published = 3.days.ago
      taken = create(:activity_pub_object, :remote, actor: author, published_at: published)
      free = Letter::Snowflake.generate_backdated(published)
      allow(Letter::Snowflake).to receive(:generate_backdated).and_return(taken.id, free)

      fetched = fetch('https://remote.example/notes/collision', published: published)

      expect(fetched).to be_persisted
      expect(fetched.id).to eq(free)
      expect(taken.reload.ap_id).not_to eq(fetched.ap_id)
    end
  end

  describe 'the id of a post delivered by its server' do
    it 'is made from the time it arrived, even when the published time is old' do
      delivered = deliver('https://remote.example/notes/late', published: 2.days.ago)

      expect(Letter::Snowflake.extract_timestamp(delivered.id)).to be_within(1.minute).of(Time.current)
    end
  end

  describe 'streaming' do
    before { allow(StreamingEvent).to receive(:publish_status) }

    it 'does not announce an old fetched post as new' do
      fetch('https://remote.example/notes/old', published: 13.hours.ago)

      expect(StreamingEvent).not_to have_received(:publish_status)
    end

    it 'announces a recent fetched post' do
      recent = fetch('https://remote.example/notes/recent', published: 11.hours.ago)

      expect(StreamingEvent).to have_received(:publish_status).with(recent)
    end

    it 'announces a delivered post even when the published time is old' do
      delivered = deliver('https://remote.example/notes/late', published: 2.days.ago)

      expect(StreamingEvent).to have_received(:publish_status).with(delivered)
    end
  end
end
