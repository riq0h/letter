# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿が引用している、まだ知らない投稿を取りに行って引用を記録する
RSpec.describe FetchQuotedObjectJob do
  include ActiveJob::TestHelper

  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:status) { create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/1') }
  let(:quoted_author) { create(:actor, :remote, domain: 'far.example', ap_id: 'https://far.example/users/carol') }
  let(:quoted_uri) { 'https://far.example/notes/77' }
  let(:quoted_document) do
    { 'id' => quoted_uri, 'type' => 'Note', 'attributedTo' => quoted_author.ap_id, 'content' => '<p>Original</p>',
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => 1.hour.ago.iso8601,
      'quote' => 'https://deep.example/notes/3' }
  end

  it 'fetches the quoted post and records the quote, without following the quote of the quoted post' do
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).with(quoted_uri).and_return(quoted_document)

    described_class.perform_now(status.id, quoted_uri)

    quoted = ActivityPubObject.find_by(ap_id: quoted_uri)
    expect(quoted).to be_present
    expect(QuotePost.find_by(object: status, quoted_object: quoted)).to be_present
    expect(described_class).not_to have_been_enqueued
  end

  it 'uses a post that became known in the meantime without fetching it' do
    quoted = create(:activity_pub_object, :remote, actor: quoted_author, ap_id: quoted_uri)
    allow(ActivityPubHttpClient).to receive(:fetch_verified!)

    described_class.perform_now(status.id, quoted_uri)

    expect(QuotePost.find_by(object: status, quoted_object: quoted)).to be_present
    expect(ActivityPubHttpClient).not_to have_received(:fetch_verified!)
  end

  it 'does nothing when the quoted post cannot be fetched' do
    allow(ActivityPubHttpClient).to receive(:fetch_verified!).and_return(nil)

    expect { described_class.perform_now(status.id, quoted_uri) }.not_to change(QuotePost, :count)
  end

  it 'does nothing when the quoting post is gone' do
    allow(ActivityPubHttpClient).to receive(:fetch_verified!)

    described_class.perform_now('0', quoted_uri)

    expect(ActivityPubHttpClient).not_to have_received(:fetch_verified!)
  end
end
