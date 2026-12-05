# frozen_string_literal: true

require 'rails_helper'

# retry_on の wait に指定した間隔で、一時的な失敗の後にジョブが積み直される
RSpec.describe 'Job retry intervals' do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  shared_examples 'a job retried after a temporary failure' do |error_class|
    it "re-enqueues itself after #{error_class}" do
      expect { job_class.perform_now(*arguments) }
        .to have_enqueued_job(job_class).with(*arguments).at(a_value > Time.current)
    end
  end

  describe PublishScheduledStatusJob do
    let(:job_class) { described_class }
    let(:arguments) { [42] }

    before do
      scheduled_status = instance_double(ScheduledStatus)
      allow(ScheduledStatus).to receive(:find_by).with(id: 42).and_return(scheduled_status)
      allow(scheduled_status).to receive(:publish!).and_raise(StandardError, 'database is locked')
    end

    it_behaves_like 'a job retried after a temporary failure', StandardError
  end

  describe SendActivityJob do
    let(:job_class) { described_class }
    let(:arguments) { ['activity-id', ['https://remote.example/inbox']] }

    before { allow(Activity).to receive(:find).and_raise(Net::OpenTimeout) }

    it_behaves_like 'a job retried after a temporary failure', Net::OpenTimeout
  end

  describe FetchLinkPreviewJob do
    let(:job_class) { described_class }
    let(:arguments) { ['https://site.example/article'] }

    before { allow(LinkPreview).to receive(:fetch_or_create).and_raise(Net::ReadTimeout) }

    it_behaves_like 'a job retried after a temporary failure', Net::ReadTimeout
  end

  describe RemoteImageCacheJob do
    let(:job_class) { described_class }
    let(:arguments) { [42] }

    before { allow(MediaAttachment).to receive(:find_by).with(id: 42).and_raise(Errno::ECONNREFUSED) }

    it_behaves_like 'a job retried after a temporary failure', Errno::ECONNREFUSED
  end
end
