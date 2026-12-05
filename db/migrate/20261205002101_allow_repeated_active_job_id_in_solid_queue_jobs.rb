# frozen_string_literal: true

# solid_queue_jobs.active_job_id の索引を、一意でないものに作り直す(Solid Queue本来のスキーマと同じ)。
#
# Active Jobの再試行(retry_on / retry_job)は、同じジョブIDのまま新しい行を登録する。
# 索引が一意だと、その登録がRecordNotUniqueで失敗し、再試行が行われない。
#
# solid_queue_jobs が無いデータベース(cache)では何もしない。
class AllowRepeatedActiveJobIdInSolidQueueJobs < ActiveRecord::Migration[8.0]
  INDEX = 'index_solid_queue_jobs_on_active_job_id'

  def up
    return unless table_exists?(:solid_queue_jobs)

    remove_index :solid_queue_jobs, name: INDEX if index_exists?(:solid_queue_jobs, :active_job_id, name: INDEX, unique: true)
    add_index :solid_queue_jobs, :active_job_id, name: INDEX unless index_exists?(:solid_queue_jobs, :active_job_id, name: INDEX)
  end

  # 再試行で同じ active_job_id の行が残っていると、一意の索引は作れずに失敗する。
  # 戻す前に、終わったジョブを SolidQueue::Job.clear_finished_in_batches で消しておく
  def down
    return unless table_exists?(:solid_queue_jobs)
    return if index_exists?(:solid_queue_jobs, :active_job_id, name: INDEX, unique: true)

    remove_index :solid_queue_jobs, name: INDEX if index_exists?(:solid_queue_jobs, :active_job_id, name: INDEX)
    add_index :solid_queue_jobs, :active_job_id, name: INDEX, unique: true
  end
end
