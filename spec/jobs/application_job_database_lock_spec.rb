# frozen_string_literal: true

require 'rails_helper'

# データベースのロックが空かずに失敗したジョブ(SQLiteのアダプタでは ActiveRecord::StatementTimeout)は、
# 失わずに、間を置いてやり直す
RSpec.describe ApplicationJob do
  include ActiveJob::TestHelper

  before do
    stub_const('LockedDatabaseExampleJob', Class.new(described_class) do
      def perform(record_id)
        raise ActiveRecord::StatementTimeout, "SQLite3::BusyException: database is locked (record #{record_id})"
      end
    end)
  end

  it 'tries a job again later when the database stays locked' do
    expect { LockedDatabaseExampleJob.perform_now(42) }.to have_enqueued_job(LockedDatabaseExampleJob).with(42)
  end
end
