# frozen_string_literal: true

require 'rails_helper'

# タグのタイムラインの並べ方とページング
RSpec.describe TimelineQuery do
  let(:author) { create(:actor, local: true) }
  let(:tag) { create(:tag, name: 'garden') }
  let(:other_tag) { create(:tag, name: 'balcony') }
  let!(:posts) do
    Array.new(5) { tagged_post('#garden', [tag]) }.sort_by(&:id)
  end

  def tagged_post(content, tags)
    create(:activity_pub_object, :note, actor: author, visibility: 'public', content: content, tags: tags)
  end

  def timeline(params = {})
    described_class.new(nil, params).build_hashtag_timeline('garden')
  end

  def selects(&)
    statements = []
    callback = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &)
    statements.grep(/FROM "objects".*"object_tags"/m)
  end

  def plan(sql)
    ActiveRecord::Base.connection.select_rows("EXPLAIN QUERY PLAN #{sql}").map(&:last).join("\n")
  end

  it 'orders a single tag by the tag rows, so the (tag_id, object_id) index is read in order' do
    expect(selects { timeline(limit: 2) }.first).to include('ORDER BY "object_tags"."object_id" DESC')
    expect(selects { timeline(limit: 2, min_id: posts[0].id) }.first).to include('ORDER BY "object_tags"."object_id" ASC')
  end

  it 'orders by the post id when posts are grouped for several any tags' do
    other_tag

    expect(selects { timeline(limit: 2, any: ['balcony']) }.first).to include('ORDER BY "objects"."id" DESC')
  end

  # 索引の選び方は統計(sqlite_stat1)で決まるので、タグの付かない投稿を足して統計を取ってから確かめる
  it 'reads a single tag from the (tag_id, object_id) index without sorting' do
    create_list(:activity_pub_object, 30, :note, actor: author, visibility: 'public')
    ActiveRecord::Base.connection.execute('ANALYZE objects')
    ActiveRecord::Base.connection.execute('ANALYZE object_tags')
    newest = plan(selects { timeline(limit: 2) }.first)
    paged = plan(selects { timeline(limit: 2, max_id: posts[3].id) }.first)

    [newest, paged].each do |steps|
      expect(steps).to include('index_object_tags_on_tag_id_and_object_id')
      expect(steps).not_to include('TEMP B-TREE FOR ORDER BY')
    end
  end

  it 'returns the newest posts first' do
    expect(timeline(limit: 3).map(&:id)).to eq(posts.last(3).reverse.map(&:id))
  end

  it 'pages with max_id, since_id and min_id' do
    expect(timeline(limit: 2, max_id: posts[3].id).map(&:id)).to eq([posts[2].id, posts[1].id])
    expect(timeline(limit: 2, since_id: posts[0].id).map(&:id)).to eq([posts[4].id, posts[3].id])
    expect(timeline(limit: 2, min_id: posts[0].id).map(&:id)).to eq([posts[2].id, posts[1].id])
  end

  it 'lists a post once and in id order when it has several of the any tags' do
    both = tagged_post('#garden #balcony', [tag, other_tag])
    only_other = tagged_post('#balcony', [other_tag])

    result = timeline(limit: 3, any: ['balcony'])

    expect(result.map(&:id)).to eq([only_other.id, both.id, posts.last.id])
  end

  it 'returns nothing for an unknown tag' do
    expect(described_class.new(nil, {}).build_hashtag_timeline('unknown')).to be_empty
  end
end
