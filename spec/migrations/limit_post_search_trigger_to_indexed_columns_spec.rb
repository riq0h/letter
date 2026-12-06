# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261206022108_limit_post_search_trigger_to_indexed_columns.rb')

RSpec.describe LimitPostSearchTriggerToIndexedColumns do
  let(:connection) { ActiveRecord::Base.connection }
  let(:actor) { create(:actor, local: true) }
  let(:post) { create(:activity_pub_object, actor: actor, local: true, visibility: 'public', content: '<p>searchable words</p>') }

  def migrate(direction, on: connection)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(on, direction)
  end

  def search_rowid(object)
    connection.select_value("SELECT rowid FROM post_search WHERE object_id = #{connection.quote(object.id)}")
  end

  def search_content(object)
    connection.select_value("SELECT content FROM post_search WHERE object_id = #{connection.quote(object.id)}")
  end

  def fts_match_count(word)
    connection.select_value("SELECT COUNT(*) FROM post_search_fts WHERE post_search_fts MATCH #{connection.quote(word)}")
  end

  # 文とそのトリガーが書き換えた行の数。検索用の表を作り直すと、投稿の1行より多くなる
  def rows_changed
    before = connection.select_value('SELECT total_changes()')
    yield
    connection.select_value('SELECT total_changes()') - before
  end

  it 'does not rebuild the search row when only counters change' do
    expect(search_rowid(post)).to be_present

    changed = rows_changed do
      ActivityPubObject.update_counters(post.id, favourites_count: 1, reblogs_count: 1, replies_count: 1)
    end

    expect(changed).to eq(1)
    expect(rows_changed { post.update_column(:updated_at, 1.minute.from_now) }).to eq(1)
    expect(search_content(post)).to eq('<p>searchable words</p>')
  end

  it 'updates the search row when the content changes' do
    post.update!(content: '<p>rewritten sentence</p>')

    expect(search_content(post)).to eq('<p>rewritten sentence</p>')
    expect(fts_match_count('rewritten')).to eq(1)
    expect(fts_match_count('searchable')).to eq(0)
  end

  it 'removes the search row when the post stops being public, and adds it back when it becomes public again' do
    expect(search_rowid(post)).to be_present

    post.update_column(:visibility, 'private')
    expect(search_rowid(post)).to be_nil
    expect(fts_match_count('searchable')).to eq(0)

    post.update_column(:visibility, 'public')
    expect(search_rowid(post)).to be_present
    expect(fts_match_count('searchable')).to eq(1)
  end

  it 'keeps posts from other servers out of the search table when they are edited' do
    remote = create(:activity_pub_object, actor: create(:actor, :remote), local: false, visibility: 'public',
                                          ap_id: 'https://remote.example/notes/1')

    remote.update_column(:content, '<p>edited elsewhere</p>')

    expect(search_rowid(remote)).to be_nil
  end

  it 'looks up the search row by an index on the post id' do
    plan = connection.select_rows("EXPLAIN QUERY PLAN DELETE FROM post_search WHERE object_id = 'x'").map(&:last).join

    expect(plan).to include('index_post_search_on_object_id')
  end

  it 'can be rolled back and applied again' do
    post
    migrate(:down)
    expect(rows_changed { ActivityPubObject.update_counters(post.id, favourites_count: 1) }).to be > 1

    2.times { migrate(:up) }
    expect(rows_changed { ActivityPubObject.update_counters(post.id, favourites_count: 1) }).to eq(1)
  end

  it 'does nothing on a database without the tables' do
    database = SQLite3::Database.new(':memory:')
    other = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(database, nil, {}, { adapter: 'sqlite3', database: ':memory:' })

    expect { migrate(:up, on: other) }.not_to raise_error
    expect { migrate(:down, on: other) }.not_to raise_error
    expect(connection.select_value("SELECT COUNT(*) FROM sqlite_schema WHERE name = 'objects_search_update'")).to eq(1)
  ensure
    other&.disconnect!
  end
end
