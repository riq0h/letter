# frozen_string_literal: true

# Solid Queue 1.7 のジョブのバッチ(SolidQueue::Batch)用のテーブルと列を足す
# (gem の add_batches_to_solid_queue.rb と同じ定義)。
#
# バッチは使っていないが、無いままだとディスパッチャが起動のたびに警告を出し、
# ジョブを登録するたびにテーブルの有無を確かめる。Solid Queue 2.0 では必須になる。
#
# solid_queue_jobs が無いデータベース(cache)では何もしない。
class AddBatchesToSolidQueue < ActiveRecord::Migration[8.0]
  JOBS_INDEX = 'index_solid_queue_jobs_on_batch_id'

  def up
    return unless table_exists?(:solid_queue_jobs)

    add_column :solid_queue_jobs, :batch_id, :bigint unless column_exists?(:solid_queue_jobs, :batch_id)
    add_index :solid_queue_jobs, :batch_id, name: JOBS_INDEX unless index_exists?(:solid_queue_jobs, :batch_id, name: JOBS_INDEX)

    create_batches unless table_exists?(:solid_queue_batches)
    create_batch_executions unless table_exists?(:solid_queue_batch_executions)
  end

  def down
    return unless table_exists?(:solid_queue_jobs)

    drop_table :solid_queue_batch_executions, if_exists: true
    drop_table :solid_queue_batches, if_exists: true
    remove_index :solid_queue_jobs, name: JOBS_INDEX if index_exists?(:solid_queue_jobs, :batch_id, name: JOBS_INDEX)
    remove_column :solid_queue_jobs, :batch_id if column_exists?(:solid_queue_jobs, :batch_id)
  end

  private

  def create_batches
    create_table :solid_queue_batches do |t|
      t.string :active_job_batch_id
      t.string :description
      t.text :on_finish
      t.text :on_success
      t.text :on_failure
      t.text :metadata
      t.integer :total_jobs, default: 0, null: false
      t.integer :completed_jobs, default: 0, null: false
      t.integer :failed_jobs, default: 0, null: false
      t.datetime :enqueued_at
      t.datetime :finished_at
      t.datetime :failed_at
      t.datetime :created_at, null: false
      t.datetime :updated_at, null: false

      t.index :active_job_batch_id, unique: true
      t.index :finished_at
    end
  end

  def create_batch_executions
    create_table :solid_queue_batch_executions do |t|
      t.bigint :job_id, null: false
      t.bigint :batch_id, null: false
      t.datetime :created_at, null: false

      t.index :job_id, unique: true
      t.index :batch_id
      t.foreign_key :solid_queue_batches, column: :batch_id, on_delete: :cascade
      t.foreign_key :solid_queue_jobs, column: :job_id, on_delete: :cascade
    end
  end
end
