# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261207000001_drop_user_limits.rb')

RSpec.describe DropUserLimits do
  let(:connection) { ActiveRecord::Base.connection }

  def migrate(direction, on: connection)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(on, direction)
  end

  after { migrate(:up) }

  it 'removes the table, and rolling back brings it back with its unique index' do
    migrate(:down)
    expect(connection.table_exists?(:user_limits)).to be true
    expect(connection.index_exists?(:user_limits, %i[actor_id limit_type], unique: true)).to be true

    2.times { migrate(:up) }
    expect(connection.table_exists?(:user_limits)).to be false
  end

  it 'does nothing on a database without the table' do
    database = SQLite3::Database.new(':memory:')
    other = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(database, nil, {}, { adapter: 'sqlite3', database: ':memory:' })

    expect { migrate(:up, on: other) }.not_to raise_error
    expect(other.tables).to be_empty
  ensure
    other&.disconnect!
  end
end
