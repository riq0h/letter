# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261206020206_add_object_id_index_to_post_search.rb')

RSpec.describe AddObjectIdIndexToPostSearch do
  # 設定名(primary / queue / cache)ごとの接続
  def connection_for(name)
    pool = ActiveRecord::Base.connection_handler.establish_connection(
      ActiveRecord::Base.configurations.configs_for(env_name: 'test', name: name),
      owner_name: "PostSearchIndexMigrationSpec#{name.camelize}"
    )
    pool.lease_connection
  end

  def migrate(connection, direction)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(connection, direction)
  end

  def index_names(connection)
    connection.select_values("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'post_search'")
  end

  %w[primary queue cache].each do |name|
    context "with the #{name} database" do
      let(:connection) { connection_for(name) }

      around do |example|
        connection.transaction do
          example.run
          raise ActiveRecord::Rollback
        end
      end

      it 'adds and removes the index, both ways and repeatedly' do
        2.times { migrate(connection, :down) }
        expect(index_names(connection)).not_to include(described_class::INDEX_NAME)

        2.times { migrate(connection, :up) }
        expect(index_names(connection)).to include(described_class::INDEX_NAME)
      end
    end
  end

  it 'does nothing in a database without the table' do
    connection = connection_for('cache')
    allow(connection).to receive(:table_exists?).and_call_original
    allow(connection).to receive(:table_exists?).with(:post_search).and_return(false)
    allow(connection).to receive(:add_index)

    migrate(connection, :up)

    expect(connection).not_to have_received(:add_index)
  end

  it 'lets the trigger that follows a removed status find its search row without reading the whole table' do
    plan = ActiveRecord::Base.connection
                             .select_rows("EXPLAIN QUERY PLAN DELETE FROM post_search WHERE object_id = '1'")
                             .flatten.join(' ')

    expect(plan).to include(described_class::INDEX_NAME)
  end
end
