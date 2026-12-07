# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿・アカウントの文書から取り込む添付・ハッシュタグ・絵文字・メンション・投票の選択肢・プロフィール欄は、
# 数の上限を超えた分だけを捨て、投稿やアカウントは取り込む。添付の説明とblurhashは、Mastodonと同じ規則で読む
RSpec.describe 'Caps on what is taken in from remote documents' do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:valid_blurhash) { 'LEHV6nWB2yk8pyo0adR*.7kCMdnj' }

  def note(id, **extra)
    { 'id' => "https://remote.example/notes/#{id}", 'type' => 'Note', 'attributedTo' => author.ap_id,
      'content' => '<p>Hello</p>', 'published' => Time.current.iso8601,
      'to' => ['https://www.w3.org/ns/activitystreams#Public'] }.merge(extra.transform_keys(&:to_s))
  end

  def import(data)
    RemoteStatusImporter.new(data, author, pushed: true).import!
  end

  def image(number, **extra)
    { 'type' => 'Document', 'mediaType' => 'image/png', 'url' => image_url(number) }.merge(extra.transform_keys(&:to_s))
  end

  def image_url(number)
    "https://files.remote.example/#{number}.png"
  end

  describe 'a new post' do
    it 'takes in the first 16 attachments with an http(s) URL and drops the rest' do
      attachments = [image(0, url: 'ftp://files.remote.example/0.png')] + (1..20).map { |n| image(n) }
      status = import(note(1, attachment: attachments))

      expect(status.ordered_media_attachments.map(&:remote_url)).to eq((1..16).map { |n| image_url(n) })
    end

    it 'describes an attachment by its summary before its name, without surrounding spaces, up to 20,000 characters' do
      status = import(note(2, attachment: [image(1, summary: '  A cat on a sofa  ', name: 'IMG_0001.png'),
                                           image(2, name: 'x' * 30_000), image(3)]))

      expect(status.ordered_media_attachments.map(&:description)).to eq(['A cat on a sofa', 'x' * 20_000, nil])
    end

    it 'keeps a blurhash in the right form and leaves out one that is not, to be computed from the file later' do
      unusable = [{ 'x' => 1 }, 'not a blurhash', "o#{'0' * 75}", valid_blurhash.chop]
      status = import(note(3, attachment: [image(1, blurhash: valid_blurhash)] +
                                          unusable.each_with_index.map { |value, n| image(n + 2, blurhash: value) }))

      expect(status.ordered_media_attachments.map(&:blurhash))
        .to eq([valid_blurhash] + ([BlurhashGenerator::PLACEHOLDER] * unusable.size))
    end

    it 'attaches the hashtags up to the limit' do
      stub_const('RemoteHashtagRecorder::MAX_HASHTAGS', 2)
      tags = %w[One Two Three].map { |name| { 'type' => 'Hashtag', 'name' => "##{name}" } }

      expect(import(note(4, tag: tags)).tags.pluck(:name)).to contain_exactly('one', 'two')
    end

    it 'takes in the custom emojis up to the limit' do
      stub_const('EmojiTagProcessing::MAX_EMOJI_TAGS', 2)
      tags = %w[one two three].map do |name|
        { 'type' => 'Emoji', 'name' => ":#{name}:", 'icon' => { 'type' => 'Image', 'url' => "https://remote.example/emoji/#{name}.png" } }
      end
      import(note(5, tag: tags))

      expect(CustomEmoji.where(domain: 'remote.example').pluck(:shortcode)).to contain_exactly('one', 'two')
    end

    it 'records the mentions of remote accounts up to the limit, and always those of the users of this server' do
      stub_const('RemoteMentionRecorder::MAX_MENTIONS', 3)
      owner = create(:actor, username: 'owner', local: true)
      known = (1..3).map { |n| create(:actor, :remote, domain: 'other.example', ap_id: "https://other.example/users/u#{n}") }
      hrefs = [known[0].ap_id, known[1].ap_id, 'https://far.example/users/dan', owner.ap_id, known[2].ap_id,
               'https://far.example/users/carol']
      status = import(note(6, tag: hrefs.map { |href| { 'type' => 'Mention', 'href' => href } }))

      expect(status.mentioned_actors).to contain_exactly(known[0], known[1], owner)
      expect(ResolveMentionJob).to have_been_enqueued.with(status.id, 'https://far.example/users/dan')
      expect(ResolveMentionJob).not_to have_been_enqueued.with(status.id, 'https://far.example/users/carol')
    end

    it 'takes in the first 1,000 options of a poll' do
      options = (1..1_001).map { |n| { 'type' => 'Note', 'name' => "Choice #{n}", 'replies' => { 'totalItems' => 1 } } }
      status = import(note(7, type: 'Question', oneOf: options, endTime: 1.day.from_now.iso8601))

      expect(status.poll.option_titles).to eq((1..1_000).map { |n| "Choice #{n}" })
      expect(status.poll.votes_count).to eq(1_000)
    end
  end

  describe 'an edit of a post' do
    let(:status) do
      create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/edited',
                                            content: '<p>first</p>', published_at: 3.hours.ago)
    end

    def edit(**extra)
      data = { 'id' => status.ap_id, 'type' => 'Note', 'content' => '<p>first</p>', 'updated' => 1.hour.ago.iso8601 }
      RemoteStatusUpdater.new(status, data.merge(extra.transform_keys(&:to_s))).apply_edit!
    end

    it 'keeps the first 16 attachments of the edit' do
      edit(attachment: (1..20).map { |n| image(n) })

      expect(status.reload.ordered_media_attachments.map(&:remote_url)).to eq((1..16).map { |n| image_url(n) })
    end

    it 'reads the description by the same rules, and keeps the blurhash when the edit brings one that is not usable' do
      media = create(:media_attachment, actor: author, object: status, remote_url: image_url(1),
                                        description: 'Old', blurhash: valid_blurhash)

      edit(attachment: [image(1, summary: 'A cat', name: 'IMG_0001.png', blurhash: '{broken}')])

      expect(media.reload).to have_attributes(description: 'A cat', blurhash: valid_blurhash)
    end

    it 'attaches the hashtags up to the limit' do
      stub_const('RemoteHashtagRecorder::MAX_HASHTAGS', 2)

      edit(tag: %w[One Two Three].map { |name| { 'type' => 'Hashtag', 'name' => "##{name}" } })

      expect(status.reload.tags.pluck(:name)).to contain_exactly('one', 'two')
    end
  end

  describe 'the tallies of a poll' do
    let(:status) do
      create(:activity_pub_object, :remote, actor: author, object_type: 'Question', ap_id: 'https://remote.example/notes/poll')
    end
    let!(:poll) do
      create(:poll, object: status, expires_at: 1.day.from_now,
                    options: [{ 'title' => 'Tea', 'votes_count' => 0 }, { 'title' => 'Coffee', 'votes_count' => 0 }])
    end
    let(:tallies) do
      { 'id' => status.ap_id, 'type' => 'Question', 'attributedTo' => author.ap_id, 'content' => '',
        'oneOf' => ['not an option', { 'name' => 'Tea', 'replies' => { 'totalItems' => 3 } },
                    { 'name' => 'Coffee', 'replies' => { 'totalItems' => 2 } }] }
    end

    it 'reads an update in the same way as when the poll was taken in, skipping items that are not options' do
      handler = Class.new do
        include ActivityPubObjectHandlers

        def initialize(sender) = @sender = sender
        def run(object_data) = update_object_content(object_data)
      end.new(author)

      handler.run(tallies)

      expect(poll.reload.options.pluck('votes_count')).to eq([3, 2])
      expect(poll.votes_count).to eq(5)
    end

    it 'reads the final tallies in the same way' do
      poll.update_columns(expires_at: 1.hour.ago)
      allow(ActivityPubHttpClient).to receive(:fetch_verified).and_return(tallies)

      PollExpirationNotifyJob.new.perform(poll.id)

      expect(poll.reload.options.pluck('votes_count')).to eq([3, 2])
    end
  end

  describe 'an account' do
    it 'keeps the first 100 profile fields' do
      uri = 'https://remote.example/users/bea'
      document = {
        'id' => uri, 'type' => 'Person', 'preferredUsername' => 'bea', 'inbox' => "#{uri}/inbox",
        'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => OpenSSL::PKey::RSA.new(2048).public_key.to_pem },
        'attachment' => (1..120).map { |n| { 'type' => 'PropertyValue', 'name' => "Field #{n}", 'value' => "Value #{n}" } }
      }

      actor = RemoteActorRecorder.create!(document)

      expect(JSON.parse(actor.fields).pluck('name')).to eq((1..100).map { |n| "Field #{n}" })
    end
  end
end
