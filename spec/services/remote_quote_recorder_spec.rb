# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿の引用は、FEP-044fの quote を含むどの書き方でも読み、引用元をまだ知らなければ
# 取りに行ってから記録する
RSpec.describe RemoteQuoteRecorder do
  include ActiveJob::TestHelper

  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:quoted_author) { create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/bob') }
  let(:quoted) { create(:activity_pub_object, :remote, actor: quoted_author, ap_id: 'https://other.example/notes/9') }
  let(:unknown_uri) { 'https://far.example/notes/77' }

  def create_activity(quote_properties, id: 'https://remote.example/notes/1')
    { 'type' => 'Create', 'actor' => sender.ap_id,
      'object' => { 'id' => id, 'type' => 'Note', 'attributedTo' => sender.ap_id, 'content' => '<p>Look at this</p>',
                    'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                    'published' => Time.current.iso8601 }.merge(quote_properties) }
  end

  def deliver(quote_properties)
    CreateActivityOrganizer.call(create_activity(quote_properties), sender).object
  end

  describe 'a received post' do
    # 受信した投稿は、フォローしている相手のものなど、こちらと関わりのあるものだけを保存する
    before { create(:follow, :accepted, actor: create(:actor, username: 'reader', local: true), target_actor: sender) }

    it 'records a quote written only with the FEP-044f quote property' do
      object = deliver('quote' => quoted.ap_id)

      expect(QuotePost.find_by(object: object, quoted_object: quoted)).to be_present
    end

    it 'records a quote whose value is an embedded object' do
      object = deliver('quote' => { 'id' => quoted.ap_id, 'type' => 'Note' })

      expect(QuotePost.find_by(object: object, quoted_object: quoted)).to be_present
    end

    it 'records a quote written with _misskey_quote' do
      object = deliver('_misskey_quote' => quoted.ap_id)

      expect(QuotePost.find_by(object: object, quoted_object: quoted)).to be_present
    end

    it 'fetches a quoted post it does not know yet' do
      object = deliver('quoteUrl' => unknown_uri)

      expect(object.quote_posts).to be_empty
      expect(FetchQuotedObjectJob).to have_been_enqueued.with(object.id, unknown_uri)
    end

    it 'does not fetch a deleted quoted post' do
      deliver('quote' => { 'type' => 'Tombstone', 'id' => unknown_uri })

      expect(FetchQuotedObjectJob).not_to have_been_enqueued
    end

    it 'does not fetch from a server the user blocks' do
      DomainBlock.create!(actor: create(:actor, local: true), domain: 'far.example')

      deliver('quote' => unknown_uri)

      expect(FetchQuotedObjectJob).not_to have_been_enqueued
    end

    it 'does not fetch a missing post of this server' do
      deliver('quote' => "#{Rails.application.config.activitypub.base_url}/users/owner/posts/1")

      expect(FetchQuotedObjectJob).not_to have_been_enqueued
    end
  end

  describe 'a fetched post' do
    let(:resolver) { Search::RemoteResolverService.new }

    def fetched(quote_properties, **)
      resolver.send(:create_remote_object, create_activity(quote_properties)['object'], **)
    end

    it 'records the quote of a known post' do
      object = fetched({ 'quote' => quoted.ap_id })

      expect(QuotePost.find_by(object: object, quoted_object: quoted)).to be_present
    end

    it 'fetches an unknown quoted post when asked to' do
      object = fetched({ 'quote' => unknown_uri }, fetch_quote: true)

      expect(FetchQuotedObjectJob).to have_been_enqueued.with(object.id, unknown_uri)
    end

    it 'does not fetch an unknown quoted post of a post taken in as a pin or as a quoted post' do
      fetched({ 'quote' => unknown_uri }, is_pinned_only: true)

      expect(FetchQuotedObjectJob).not_to have_been_enqueued
    end

    it 'does not notify the user about a quote in an old post' do
      owner = create(:actor, username: 'owner', local: true)
      mine = create(:activity_pub_object, actor: owner)

      old = resolver.send(:create_remote_object,
                          create_activity({ 'quote' => mine.ap_id })['object'].merge('published' => 2.days.ago.iso8601))

      expect(QuotePost.find_by(object: old, quoted_object: mine)).to be_present
      expect(Notification.where(account: owner)).to be_empty
    end
  end
end
