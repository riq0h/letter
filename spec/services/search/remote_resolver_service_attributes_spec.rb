# frozen_string_literal: true

require 'rails_helper'

# 取得した投稿(返信の取り込み・ブーストの対象・検索など)にも、受信した投稿と同じ属性を保存する
RSpec.describe Search::RemoteResolverService do
  include ActiveJob::TestHelper

  let(:service) { described_class.new }
  let!(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }

  def note(overrides = {})
    { 'id' => 'https://remote.example/notes/2', 'type' => 'Note', 'attributedTo' => author.ap_id,
      'content' => '<p>reply</p>', 'published' => Time.current.iso8601,
      'to' => ['https://www.w3.org/ns/activitystreams#Public'] }.merge(overrides)
  end

  it 'keeps the reply target, the sensitive flag, the url and the conversation' do
    object = service.send(:create_remote_object, note(
                                                   'inReplyTo' => 'https://remote.example/notes/1',
                                                   'sensitive' => true,
                                                   'url' => 'https://remote.example/@alice/2',
                                                   'conversation' => 'tag:remote.example,2026:objectId=1'
                                                 ))

    expect(object.in_reply_to_ap_id).to eq('https://remote.example/notes/1')
    expect(object.sensitive).to be(true)
    expect(object.url).to eq('https://remote.example/@alice/2')
    expect(object.conversation_ap_id).to eq('tag:remote.example,2026:objectId=1')
  end

  it 'takes the reply target from an embedded object' do
    object = service.send(:create_remote_object, note('inReplyTo' => { 'id' => 'https://remote.example/notes/1' }))

    expect(object.in_reply_to_ap_id).to eq('https://remote.example/notes/1')
  end

  it 'creates a poll the same way as a received one, closing time included' do
    ends_at = 3.hours.from_now.change(usec: 0)
    question = note('type' => 'Question', 'endTime' => ends_at.iso8601, 'closed' => false,
                    'oneOf' => [{ 'type' => 'Note', 'name' => 'Yes', 'replies' => { 'totalItems' => 2 } },
                                { 'type' => 'Note', 'name' => 'No', 'replies' => { 'totalItems' => 1 } }])

    object = nil
    expect { object = service.send(:create_remote_object, question) }.to have_enqueued_job(PollExpirationNotifyJob)

    expect(object.poll.expires_at).to eq(ends_at)
    expect(object.poll.option_titles).to eq(%w[Yes No])
  end

  it 'treats a poll marked closed without a time as closed now, like Mastodon' do
    question = note('type' => 'Question', 'endTime' => 3.hours.from_now.iso8601, 'closed' => true,
                    'oneOf' => [{ 'type' => 'Note', 'name' => 'Yes' }, { 'type' => 'Note', 'name' => 'No' }])

    object = service.send(:create_remote_object, question)

    expect(object.poll.expires_at).to be_within(5.seconds).of(Time.current)
  end

  it 'creates a poll without an end time when the document has none' do
    question = note('type' => 'Question',
                    'oneOf' => [{ 'type' => 'Note', 'name' => 'Yes' }, { 'type' => 'Note', 'name' => 'No' }])

    object = nil
    expect { object = service.send(:create_remote_object, question) }.not_to have_enqueued_job(PollExpirationNotifyJob)

    expect(object.poll.expires_at).to be_nil
    expect(object.poll).not_to be_expired
  end
end
