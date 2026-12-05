# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261205002101_allow_repeated_active_job_id_in_solid_queue_jobs.rb')

# Active Jobの再試行は、同じジョブIDのまま新しい行を solid_queue_jobs に登録する
RSpec.describe 'Solid Queue retries' do # rubocop:disable RSpec/DescribeClass
  let(:job_class) do
    Class.new(ApplicationJob) do
      self.queue_adapter = :solid_queue

      def self.name = 'RetryEnqueueSpecJob'

      retry_on IOError, wait: 30.seconds, attempts: 3

      def perform(mode)
        raise IOError, 'temporary failure' if mode == 'retry_on'

        retry_job(wait: 30.seconds) if executions < 2
      end
    end
  end

  before do
    stub_const('RetryEnqueueSpecJob', job_class)

    # 一意の索引が付いたデータベースにマイグレーションを当てた状態で確かめる
    connection = SolidQueue::Job.connection
    index = AllowRepeatedActiveJobIdInSolidQueueJobs::INDEX
    connection.remove_index :solid_queue_jobs, name: index, if_exists: true
    connection.add_index :solid_queue_jobs, :active_job_id, name: index, unique: true
    migration = AllowRepeatedActiveJobIdInSolidQueueJobs.new
    migration.verbose = false
    migration.exec_migration(connection, :up)
  end

  def rows_for(job)
    SolidQueue::Job.where(active_job_id: job.job_id).order(:id)
  end

  it 'enqueues the retry of retry_on as a second row with the same job id' do
    job = job_class.perform_later('retry_on')
    expect(rows_for(job).count).to eq(1)

    ActiveJob::Base.execute(job.serialize)

    rows = rows_for(job)
    expect(rows.count).to eq(2)
    expect(rows.last.arguments['executions']).to eq(1)
    expect(rows.last.scheduled_at).to be_within(10.seconds).of(30.seconds.from_now)
    expect(SolidQueue::ScheduledExecution.where(job_id: rows.last.id)).to exist
  end

  it 'enqueues the retry of retry_job as a second row with the same job id' do
    job = job_class.perform_later('retry_job')

    ActiveJob::Base.execute(job.serialize)

    expect(rows_for(job).count).to eq(2)
  end
end
