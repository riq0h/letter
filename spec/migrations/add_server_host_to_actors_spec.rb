# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261208000001_add_server_host_to_actors.rb')

RSpec.describe AddServerHostToActors do
  let(:connection) { ActiveRecord::Base.connection }

  def migrate(direction, on: connection)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(on, direction)
  end

  after do
    migrate(:up)
    Actor.reset_column_information
  end

  def actor_triggers
    connection.select_values("SELECT name FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'actors' ORDER BY name")
  end

  # アカウント検索の索引は actors のトリガーで同期している。取り消しで表を作り直すと、トリガーが消える
  it 'keeps the triggers of the account search when rolled back, and the search follows renamed accounts' do
    account = create(:actor, :remote, username: 'mika', domain: 'far.example')
    migrate(:down)
    Actor.reset_column_information
    account.reload.update!(username: 'mikan')

    expect(actor_triggers).to eq(%w[actors_search_delete actors_search_insert actors_search_update])
    expect(connection.select_values("SELECT username FROM actor_search WHERE rowid = #{account.id}")).to eq(['mikan'])
  end

  it 'can be rolled back and applied again, and applying twice changes nothing' do
    migrate(:down)
    expect(connection.column_exists?(:actors, :server_host)).to be false
    expect(connection.index_exists?(:actors, :server_host)).to be false

    2.times { migrate(:up) }
    expect(connection.columns(:actors).find { |column| column.name == 'server_host' }).to have_attributes(null: true, default: nil)
    expect(connection.index_exists?(:actors, :server_host, name: 'index_actors_on_server_host')).to be true
  end

  it 'leaves the accounts that existed before as they were' do
    account = create(:actor, :remote, username: 'mika', domain: 'far.example')
    migrate(:down)

    migrate(:up)
    Actor.reset_column_information

    expect(Actor.find(account.id)).to have_attributes(acct: 'mika@far.example', server_host: nil, server_domains: ['far.example'])
  end

  it 'does nothing on a database without the table' do
    database = SQLite3::Database.new(':memory:')
    other = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(database, nil, {}, { adapter: 'sqlite3', database: ':memory:' })

    expect { migrate(:up, on: other) }.not_to raise_error
    expect { migrate(:down, on: other) }.not_to raise_error
    expect(other.tables).to be_empty
  ensure
    other&.disconnect!
  end
end
