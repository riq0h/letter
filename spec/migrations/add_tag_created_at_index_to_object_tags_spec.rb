# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261206020106_add_tag_created_at_index_to_object_tags.rb')

RSpec.describe AddTagCreatedAtIndexToObjectTags do
  # 設定名(primary / queue / cache)ごとの接続
  def connection_for(name)
    pool = ActiveRecord::Base.connection_handler.establish_connection(
      ActiveRecord::Base.configurations.configs_for(env_name: 'test', name: name),
      owner_name: "TagIndexMigrationSpec#{name.camelize}"
    )
    pool.lease_connection
  end

  def migrate(connection, direction)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(connection, direction)
  end

  def index_columns(connection)
    connection.indexes(:object_tags).to_h { |index| [index.name, index.columns] }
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

      it 'replaces the index on the tag with one on the tag and the time, both ways and repeatedly' do
        2.times { migrate(connection, :down) }
        expect(index_columns(connection)).to include(described_class::SINGLE_INDEX_NAME => ['tag_id'])
        expect(index_columns(connection)).not_to include(described_class::INDEX_NAME)

        2.times { migrate(connection, :up) }
        expect(index_columns(connection)).to include(described_class::INDEX_NAME => %w[tag_id created_at])
        expect(index_columns(connection)).not_to include(described_class::SINGLE_INDEX_NAME)
      end
    end
  end

  it 'does nothing in a database without the table' do
    connection = connection_for('cache')
    allow(connection).to receive(:table_exists?).and_call_original
    allow(connection).to receive(:table_exists?).with(:object_tags).and_return(false)
    allow(connection).to receive(:add_index)

    migrate(connection, :up)

    expect(connection).not_to have_received(:add_index)
  end
end
