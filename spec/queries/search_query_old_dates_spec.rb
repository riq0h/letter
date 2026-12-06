# frozen_string_literal: true

require 'rails_helper'

# 投稿のIDは文字列として大小を比べるので、検索の日付の範囲の境界は、今のIDと同じ桁数にする。
# IDが17桁になる前(2021年1月より前)の日付を指定しても、範囲が正しく効く
RSpec.describe SearchQuery do
  let(:author) { create(:actor, local: true) }
  let!(:post) do
    create(:activity_pub_object, :note, actor: author, local: true, visibility: 'public',
                                        content: '<p>search window example</p>', content_plaintext: 'search window example')
  end

  def search(**range)
    described_class.new(query: 'window', **range).search.map(&:id)
  end

  it 'finds today\'s posts when searching since a date before 2021' do
    expect(search(since_time: Time.utc(2020, 1, 1))).to include(post.id)
  end

  it 'finds no post of today when searching until a date before 2021' do
    expect(search(until_time: Time.utc(2020, 1, 1))).not_to include(post.id)
  end

  it 'finds today\'s posts when searching since a date before the epoch of the IDs' do
    expect(search(since_time: Time.utc(2015, 1, 1))).to include(post.id)
  end
end
