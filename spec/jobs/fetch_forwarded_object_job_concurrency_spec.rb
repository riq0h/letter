# frozen_string_literal: true

require 'rails_helper'

# 2つのリレーが同じ投稿をほぼ同時に中継してくると、取り直すジョブが2つ積まれる。同じ投稿の取得は1つずつ
# 行い、後のジョブは先のジョブが終わるまで順番を待つ(待つ間はワーカーを使わない)
RSpec.describe FetchForwardedObjectJob do
  let(:job_class) do
    Class.new(described_class) do
      self.queue_adapter = :solid_queue

      def self.name = 'FetchForwardedObjectJobQueueSpec'
    end
  end
  let(:relay_a) { create(:relay, :accepted) }
  let(:relay_b) { create(:relay, :accepted) }

  before { stub_const('FetchForwardedObjectJobQueueSpec', job_class) }

  def executions(model)
    model.where(job_id: SolidQueue::Job.where(class_name: job_class.name).select(:id)).count
  end

  it 'makes the second fetch of the same post wait for the first, whichever relay passed it on' do
    job_class.perform_later('https://origin.example/notes/1', nil, relay_a.id)
    job_class.perform_later('https://origin.example/notes/1', nil, relay_b.id)
    job_class.perform_later('https://origin.example/notes/2', nil, relay_a.id)

    expect(executions(SolidQueue::ReadyExecution)).to eq(2)
    expect(executions(SolidQueue::BlockedExecution)).to eq(1)
  end
end
