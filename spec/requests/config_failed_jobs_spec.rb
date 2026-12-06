# frozen_string_literal: true

require 'rails_helper'

# 設定画面に、失敗したまま残っているジョブの数を出す
RSpec.describe 'Failed jobs on the config page', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }

  before { post '/login', params: { username: user.username, password: 'correct-horse-battery' } }

  it 'shows how many failed jobs are left' do
    job = SolidQueue::Job.create!(queue_name: 'default', class_name: 'ExampleJob', arguments: '[]', priority: 0,
                                  active_job_id: 'config-maintenance-failed')
    job.ready_execution&.delete
    SolidQueue::FailedExecution.insert({ job_id: job.id, error: '{}', created_at: Time.current })

    get '/config'

    expect(response.body).to include('失敗したまま残っているジョブ: 1件')
  end
end
