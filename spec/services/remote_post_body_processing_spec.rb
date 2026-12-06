# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿には、自分の投稿のための本文の処理(本文の書き換え、本文からのタグ・メンション)を行わない。
# タグ・メンションは tag から記録し、リンクプレビューは先頭のURLだけを取りに行く
RSpec.describe 'Body of a post from another server' do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:body) do
    '<p title="say &quot;hi&quot;">@owner see https://news.example/a#readme and #1 #bodytag ' \
      '<a href="https://second.example/page">second.example/page</a></p>'
  end

  # 受信した投稿は、フォローしている相手のものなど、こちらと関わりのあるものだけを保存する
  before { create(:follow, :accepted, actor: owner, target_actor: sender) }

  def note(id, content, extra = {})
    { 'id' => id, 'type' => 'Note', 'attributedTo' => sender.ap_id, 'content' => content,
      'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'] }.merge(extra)
  end

  def take_in(id, content, extra = {})
    CreateActivityOrganizer.call({ 'type' => 'Create', 'object' => note(id, content, extra) }, sender).object
  end

  def fetch(id, content, extra = {})
    Search::RemoteResolverService.new.send(:create_remote_object, note(id, content, extra))
  end

  def preview_jobs
    enqueued_jobs.select { |job| job['job_class'] == 'FetchLinkPreviewJob' }
  end

  def preview_urls
    preview_jobs.map { |job| job['arguments'].first }
  end

  shared_examples 'a post from another server' do |how|
    it 'keeps the body as it was sent' do
      object = send(how, 'https://remote.example/notes/1', body)

      expect(object.reload.content).to eq(body)
    end

    it 'takes hashtags from the tag array only' do
      object = send(how, 'https://remote.example/notes/2', body, 'tag' => [{ 'type' => 'Hashtag', 'name' => '#Declared' }])

      expect(object.reload.tags.pluck(:name)).to eq(['declared'])
    end

    it 'does not turn an unlinked @name in the body into a mention of the user of this server' do
      object = send(how, 'https://remote.example/notes/3', body)

      expect(object.reload.mentions).to be_empty
      expect(Notification.where(account: owner)).to be_empty
    end

    it 'schedules the link preview of the first URL only, after a delay' do
      send(how, 'https://remote.example/notes/4', body)

      expect(preview_urls).to eq(['https://news.example/a#readme'])
      expect(preview_jobs.first['scheduled_at']).to be_present
    end

    it 'does not schedule a link preview for a post with an attachment' do
      attachment = { 'type' => 'Document', 'mediaType' => 'image/png', 'url' => 'https://remote.example/media/1.png' }
      send(how, 'https://remote.example/notes/5', body, 'attachment' => [attachment])

      expect(preview_jobs).to be_empty
    end

    it 'does not schedule a link preview that was fetched within a week, however old the record is' do
      LinkPreview.create!(url: 'https://news.example/a#readme', title: 'News', created_at: 1.month.ago, updated_at: 6.days.ago)
      send(how, 'https://remote.example/notes/6', body)

      expect(preview_jobs).to be_empty
    end

    it 'schedules a link preview again when the stored one was fetched more than a week ago' do
      LinkPreview.create!(url: 'https://news.example/a#readme', title: 'News', created_at: 1.month.ago, updated_at: 8.days.ago)
      send(how, 'https://remote.example/notes/6-old', body)

      expect(preview_urls).to eq(['https://news.example/a#readme'])
    end

    it 'does not schedule a link preview for a URL that could not be fetched within the last day' do
      LinkPreview.create!(url: 'https://news.example/a#readme', updated_at: 23.hours.ago)
      send(how, 'https://remote.example/notes/6-failed', body)

      expect(preview_jobs).to be_empty
    end

    it 'schedules a link preview again a day after the URL could not be fetched' do
      LinkPreview.create!(url: 'https://news.example/a#readme', created_at: 2.days.ago, updated_at: 25.hours.ago)
      send(how, 'https://remote.example/notes/6-retry', body)

      expect(preview_urls).to eq(['https://news.example/a#readme'])
    end

    it 'does not schedule a link preview for a post that declares a quote of a post unknown to this server' do
      quoting = '<p>RE: https://other.example/notes/unknown</p><p>see https://news.example/a</p>'

      %w[quoteUrl _misskey_quote quoteUri quote].each_with_index do |key, index|
        send(how, "https://remote.example/notes/quoting-#{index}", quoting, key => 'https://other.example/notes/unknown')
      end

      expect(preview_jobs).to be_empty
    end
  end

  describe 'a received post (Create)' do
    it_behaves_like 'a post from another server', :take_in

    it 'does not schedule a link preview for a post with a quote of a stored post' do
      quoted = create(:activity_pub_object, :remote, actor: sender, ap_id: 'https://remote.example/notes/quoted', content: '<p>quoted</p>')
      take_in('https://remote.example/notes/7', body, 'quoteUrl' => quoted.ap_id)

      expect(preview_jobs).to be_empty
    end

    it 'schedules one fetch for posts with the same link that arrive in a row' do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      take_in('https://remote.example/notes/8', body)
      take_in('https://remote.example/notes/9', body)

      expect(preview_urls).to eq(['https://news.example/a#readme'])
    end
  end

  describe 'a fetched post' do
    it_behaves_like 'a post from another server', :fetch
  end

  describe 'a post of this server' do
    it 'schedules the link preview of the first URL only, at once' do
      create(:activity_pub_object, actor: owner, content: 'https://first.example/a と https://second.example/b')

      expect(preview_urls).to eq(['https://first.example/a'])
      expect(preview_jobs.first['scheduled_at']).to be_nil
    end
  end
end
