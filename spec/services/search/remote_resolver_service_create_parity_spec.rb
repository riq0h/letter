# frozen_string_literal: true

require 'rails_helper'

# 取得した投稿(返信の取り込み・ブーストの対象・検索)にも、受信した投稿(Create)と同じものを保存する。
# 後から同じ投稿のCreateが届いても作り直さないので、取得したときに欠けたものは補われない
RSpec.describe Search::RemoteResolverService do
  include ActiveJob::TestHelper

  let(:service) { described_class.new }
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let!(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:quoted) { create(:activity_pub_object, actor: owner) }

  def note(published)
    { 'id' => 'https://remote.example/notes/1', 'type' => 'Note', 'attributedTo' => author.ap_id,
      'content' => '<p>Hello</p>', 'published' => published.iso8601,
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'quoteUrl' => quoted.ap_id,
      'tag' => [{ 'type' => 'Hashtag', 'name' => '#Letterpress' }] }
  end

  before { create(:follow, :accepted, actor: owner, target_actor: author) }

  it 'saves the hashtags and the quote of a fetched post, and adds a recent one to the home timeline' do
    object = service.send(:create_remote_object, note(1.hour.ago))

    expect(object.tags.pluck(:name)).to eq(['letterpress'])
    expect(QuotePost.find_by(object: object, quoted_object: quoted)).to be_present
    expect(HomeFeedEntry.where(object_id: object.id.to_s)).to exist
  end

  it 'keeps a fetched post older than 12 hours out of the home timeline' do
    object = service.send(:create_remote_object, note(13.hours.ago))

    expect(object).to be_persisted
    expect(HomeFeedEntry.where(object_id: object.id.to_s)).not_to exist
  end
end
