# frozen_string_literal: true

require 'rails_helper'

# 投稿検索の演算子(Mastodonと同じ書き方)。扱う演算子は条件として効かせ、扱わない「名前:値」はふつうの語にする
RSpec.describe SearchQuery do
  let(:owner) { create(:actor, local: true) }

  def post_with(text, **attrs)
    create(:activity_pub_object, :note, actor: owner, local: true, visibility: 'public', content: "<p>#{text}</p>", **attrs)
  end

  def search(text, current_user: owner)
    described_class.new(query: text, current_user: current_user).search.to_a
  end

  describe 'has: and is:' do
    let!(:with_photo) { post_with('旅行の写真').tap { |post| create(:media_attachment, actor: owner, object: post) } }
    let!(:without_photo) { post_with('旅行の話') }

    it 'finds only posts with media for has:media' do
      expect(search('has:media 旅行')).to contain_exactly(with_photo)
    end

    it 'finds only posts without media for -has:media' do
      expect(search('-has:media 旅行')).to contain_exactly(without_photo)
    end

    it 'finds only replies for is:reply' do
      reply = post_with('旅行の続き', in_reply_to_ap_id: without_photo.ap_id)

      expect(search('is:reply 旅行')).to contain_exactly(reply)
    end
  end

  describe 'before:, after: and during:' do
    let!(:may) { post_with('旅行の計画', published_at: Time.zone.parse('2025-05-20 12:00')) }
    let!(:june_first) { post_with('旅行の出発', published_at: Time.zone.parse('2025-06-01 21:00')) }
    let!(:july) { post_with('旅行の思い出', published_at: Time.zone.parse('2025-07-03 08:00')) }

    it 'finds posts published before the day' do
      expect(search('before:2025-06-01 旅行')).to contain_exactly(may)
    end

    it 'finds posts published after the day, the day itself excluded' do
      expect(search('after:2025-06-01 旅行')).to contain_exactly(july)
    end

    it 'finds posts published on the day' do
      expect(search('during:2025-06-01 旅行')).to contain_exactly(june_first)
    end
  end

  describe 'from:me' do
    it 'searches own posts of every visibility, with or without words' do
      public_post = post_with('旅行の写真')
      private_post = post_with('旅行の秘密', visibility: 'private')
      direct_post = post_with('旅行のDM', visibility: 'direct')

      expect(search('from:me 旅行')).to contain_exactly(public_post, private_post, direct_post)
      expect(search('from:me')).to contain_exactly(public_post, private_post, direct_post)
    end

    it 'finds nothing without a logged in account' do
      post_with('旅行の写真')

      expect(search('from:me 旅行', current_user: nil)).to be_empty
    end
  end

  it 'treats other name:value words as words' do
    hit = post_with('memo to:later 旅行')
    post_with('旅行 later')

    expect(search('to:later 旅行')).to contain_exactly(hit)
  end
end
