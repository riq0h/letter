# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261205002101_allow_repeated_active_job_id_in_solid_queue_jobs.rb')

RSpec.describe AllowRepeatedActiveJobIdInSolidQueueJobs do
  let(:index_name) { described_class::INDEX }

  # 設定名(primary / queue / cache)ごとの接続
  def connection_for(name)
    pool = ActiveRecord::Base.connection_handler.establish_connection(
      ActiveRecord::Base.configurations.configs_for(env_name: 'test', name: name),
      owner_name: "MigrationSpec#{name.camelize}"
    )
    pool.lease_connection
  end

  def migrate(connection, direction)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(connection, direction)
  end

  def active_job_id_index(connection)
    connection.indexes(:solid_queue_jobs).find { |index| index.name == index_name }
  end

  # 一意の索引が付いた状態を作る
  def make_unique(connection)
    connection.remove_index :solid_queue_jobs, name: index_name, if_exists: true
    connection.add_index :solid_queue_jobs, :active_job_id, name: index_name, unique: true
  end

  def insert_job(connection, active_job_id)
    now = connection.quote(Time.current)
    connection.execute(<<~SQL.squish)
      INSERT INTO solid_queue_jobs (queue_name, class_name, priority, active_job_id, created_at, updated_at)
      VALUES ('default', 'ExampleJob', 0, #{connection.quote(active_job_id)}, #{now}, #{now})
    SQL
  end

  %w[primary queue].each do |name|
    context "with the #{name} database" do
      let(:connection) { connection_for(name) }

      around do |example|
        connection.transaction do
          example.run
          raise ActiveRecord::Rollback
        end
      end

      it 'replaces the unique index with a non-unique one' do
        make_unique(connection)
        insert_job(connection, 'same-id')
        expect { insert_job(connection, 'same-id') }.to raise_error(ActiveRecord::RecordNotUnique)

        migrate(connection, :up)

        expect(active_job_id_index(connection).unique).to be(false)
        expect { insert_job(connection, 'same-id') }.not_to raise_error
      end

      it 'does nothing when the index is already non-unique' do
        migrate(connection, :up)

        expect { migrate(connection, :up) }.not_to raise_error
        expect(active_job_id_index(connection).unique).to be(false)
      end

      it 'creates the index when the table has none' do
        connection.remove_index :solid_queue_jobs, name: index_name, if_exists: true

        migrate(connection, :up)

        expect(active_job_id_index(connection).unique).to be(false)
      end

      it 'restores the unique index on the way down' do
        migrate(connection, :up)

        migrate(connection, :down)

        expect(active_job_id_index(connection).unique).to be(true)
      end
    end
  end

  context 'with a database that has no solid_queue_jobs table' do
    let(:connection) { connection_for('cache') }

    around do |example|
      connection.transaction do
        connection.drop_table :solid_queue_jobs, if_exists: true, force: :cascade
        example.run
        raise ActiveRecord::Rollback
      end
    end

    it 'does nothing in either direction' do
      expect { migrate(connection, :up) }.not_to raise_error
      expect { migrate(connection, :down) }.not_to raise_error
      expect(connection.table_exists?(:solid_queue_jobs)).to be(false)
    end
  end
end
