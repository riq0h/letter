# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261206020108_tune_indexes_for_tags_media_cache_and_actors.rb')

RSpec.describe TuneIndexesForTagsMediaCacheAndActors do
  let(:connection) { ActiveRecord::Base.connection }
  let(:added) { described_class::ADDED.map { |table, _columns, options| [table, options[:name]] } }
  let(:removed) { described_class::REMOVED.map { |table, _columns, options| [table, options[:name]] } }

  def migrate(direction, on: connection)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(on, direction)
  end

  def index_names(table)
    connection.indexes(table).map(&:name)
  end

  def plan(sql)
    connection.select_rows("EXPLAIN QUERY PLAN #{sql}").map(&:last).join("\n")
  end

  it 'leaves the schema with the added indexes and without the removed ones' do
    added.each { |table, name| expect(index_names(table)).to include(name) }
    removed.each { |table, name| expect(index_names(table)).not_to include(name) }
  end

  it 'can be rolled back and applied again, and applying twice changes nothing' do
    migrate(:down)
    removed.each { |table, name| expect(index_names(table)).to include(name) }
    added.each { |table, name| expect(index_names(table)).not_to include(name) }

    2.times { migrate(:up) }
    added.each { |table, name| expect(index_names(table)).to include(name) }
    removed.each { |table, name| expect(index_names(table)).not_to include(name) }
  end

  it 'indexes only cached media for the cleanup' do
    index = connection.indexes(:media_attachments).find { |i| i.name == 'idx_media_attachments_cached_updated_at' }

    expect(index).to have_attributes(columns: ['updated_at'], where: "processing_status = 'cached'")
  end

  it 'does nothing on a database without the tables' do
    database = SQLite3::Database.new(':memory:')
    other = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(database, nil, {}, { adapter: 'sqlite3', database: ':memory:' })

    expect { migrate(:up, on: other) }.not_to raise_error
    expect { migrate(:down, on: other) }.not_to raise_error
    expect(other.tables).to be_empty
  ensure
    other&.disconnect!
  end

  it 'lets the cached media cleanup, the tag usage count and account lookups use the indexes' do
    cleanup = MediaAttachment.where(processing_status: 'cached').where(updated_at: ...14.days.ago)
    usage = ObjectTag.where(tag_id: 1, created_at: Date.current.beginning_of_day..)
    account = Actor.where(username: 'alice', domain: 'remote.example')

    expect(plan(cleanup.to_sql)).to include('idx_media_attachments_cached_updated_at')
    expect(plan(usage.to_sql)).to include('index_object_tags_on_tag_id_and_created_at')
    expect(plan(account.to_sql)).to include('index_actors_on_username_and_domain')
    expect(plan(Actor.where(local: true).select(:id).to_sql)).to include('idx_actors_local_domain')
  end
end
