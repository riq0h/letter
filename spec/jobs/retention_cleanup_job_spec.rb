# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RetentionCleanupJob do
  describe 'link previews' do
    let!(:unused) { LinkPreview.create!(url: 'https://news.example/old', title: 'Old', updated_at: 400.days.ago) }
    let!(:used) { LinkPreview.create!(url: 'https://news.example/used', title: 'Used', created_at: 400.days.ago, updated_at: 3.days.ago) }

    it 'removes nothing while no retention period is set' do
      described_class.perform_now

      expect(LinkPreview.count).to eq(2)
    end

    it 'removes previews that were not used for the configured period' do
      InstanceConfig.set('link_preview_retention_days', '360')

      described_class.perform_now

      expect(LinkPreview.ids).to contain_exactly(used.id)
      expect(unused.class.exists?(unused.id)).to be false
    end

    it 'keeps a preview that was shown recently even when it was fetched long ago' do
      shown = LinkPreview.create!(url: 'https://news.example/shown', title: 'Shown', updated_at: 400.days.ago, last_used_at: 3.days.ago)
      forgotten = LinkPreview.create!(url: 'https://news.example/forgotten', title: 'Forgotten', updated_at: 500.days.ago,
                                      last_used_at: 400.days.ago)
      InstanceConfig.set('link_preview_retention_days', '360')

      described_class.perform_now

      expect(LinkPreview.ids).to contain_exactly(used.id, shown.id)
      expect(LinkPreview.exists?(forgotten.id)).to be false
    end
  end

  describe 'tag usage histories' do
    let(:tag) { create(:tag) }
    let!(:old) { TagUsageHistory.create!(tag: tag, date: 40.days.ago.to_date, uses: 1) }
    let!(:recent) { TagUsageHistory.create!(tag: tag, date: 5.days.ago.to_date, uses: 1) }

    it 'removes nothing while no retention period is set' do
      described_class.perform_now

      expect(TagUsageHistory.ids).to contain_exactly(old.id, recent.id)
    end

    it 'removes the days older than the configured period' do
      InstanceConfig.set('tag_history_retention_days', '28')

      described_class.perform_now

      expect(TagUsageHistory.ids).to contain_exactly(recent.id)
    end
  end

  describe 'failed jobs' do
    def failed_job(active_job_id, failed_at)
      job = SolidQueue::Job.create!(queue_name: 'default', class_name: 'ExampleJob', arguments: '[]', priority: 0,
                                    active_job_id: active_job_id)
      job.ready_execution&.delete
      SolidQueue::FailedExecution.insert({ job_id: job.id, error: '{}', created_at: failed_at })
      job
    end

    let!(:old) { failed_job('retention-old', 90.days.ago) }
    let!(:recent) { failed_job('retention-recent', 2.days.ago) }
    let!(:waiting) do
      SolidQueue::Job.create!(queue_name: 'default', class_name: 'ExampleJob', arguments: '[]', priority: 0,
                              active_job_id: 'retention-waiting', created_at: 90.days.ago)
    end

    it 'removes nothing while no retention period is set' do
      described_class.perform_now

      expect(SolidQueue::FailedExecution.where(job_id: [old.id, recent.id]).count).to eq(2)
    end

    it 'removes failed jobs older than the configured period together with their job rows' do
      InstanceConfig.set('failed_job_retention_days', '60')

      described_class.perform_now

      expect(SolidQueue::FailedExecution.pluck(:job_id)).to contain_exactly(recent.id)
      expect(SolidQueue::Job.where(id: [old.id, recent.id, waiting.id]).ids).to contain_exactly(recent.id, waiting.id)
    end

    it 'removes the record of the recurring run of a failed job' do
      InstanceConfig.set('failed_job_retention_days', '60')
      SolidQueue::RecurringExecution.insert({ job_id: old.id, task_key: 'retention_spec', run_at: 90.days.ago, created_at: 90.days.ago })

      described_class.perform_now

      expect(SolidQueue::Job.exists?(old.id)).to be false
      expect(SolidQueue::RecurringExecution.where(task_key: 'retention_spec')).to be_empty
    end
  end

  it 'runs the later stages when an earlier one fails' do
    InstanceConfig.set('tag_history_retention_days', '28')
    history = TagUsageHistory.create!(tag: create(:tag), date: 40.days.ago.to_date, uses: 1)
    allow(LinkPreview).to receive(:where).and_raise(ActiveRecord::StatementInvalid, 'database is locked')
    InstanceConfig.set('link_preview_retention_days', '360')

    described_class.perform_now

    expect(TagUsageHistory.exists?(history.id)).to be false
  end
end
