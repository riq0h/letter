# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261206030401_add_last_used_at_to_link_previews.rb')

RSpec.describe AddLastUsedAtToLinkPreviews do
  let(:connection) { ActiveRecord::Base.connection }

  def migrate(direction, on: connection)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(on, direction)
  end

  after do
    migrate(:up)
    LinkPreview.reset_column_information
  end

  it 'can be rolled back and applied again, and applying twice changes nothing' do
    migrate(:down)
    expect(connection.column_exists?(:link_previews, :last_used_at)).to be false

    2.times { migrate(:up) }
    expect(connection.columns(:link_previews).find { |column| column.name == 'last_used_at' }).to have_attributes(null: true, default: nil)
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
