# frozen_string_literal: true

require 'rails_helper'

# config/queue.yml のワーカーの組と、ジョブのキューの対応
RSpec.describe 'config/queue.yml' do # rubocop:disable RSpec/DescribeClass
  let(:configuration) { SolidQueue::Configuration.new(config_file: Rails.root.join('config/queue.yml').to_s) }
  let(:worker_pools) do
    configuration.configured_processes.select { |process| process.kind == :worker }
                 .map { |process| Array(process.attributes[:queues]).map(&:to_s) }
  end
  let(:job_classes) do
    Rails.application.eager_load!
    ActiveJob::Base.descendants - [ApplicationJob]
  end

  # キュー名をブロックで決めるジョブ(Active Storage など)もあるので、インスタンスから読む。
  # メールのジョブは、メーラーの設定(deliver_later_queue_name。無ければ既定のキュー)で決まる
  def queue_of(job_class)
    return (ActionMailer::Base.deliver_later_queue_name || 'default').to_s if job_class <= ActionMailer::MailDeliveryJob

    job_class.new.queue_name.to_s
  end

  def pool_of(queue)
    worker_pools.find { |queues| queues.include?(queue) }
  end

  it 'is a valid Solid Queue configuration' do
    expect(configuration).to be_valid, configuration.errors.full_messages.join(', ')
  end

  it 'names every queue explicitly, each in one pool' do
    queues = worker_pools.flatten

    expect(queues).to all(match(/\A[a-z_]+\z/))
    expect(queues).to eq(queues.uniq)
  end

  it 'runs every job class in a queue that a worker processes' do
    unprocessed = job_classes.reject { |job_class| pool_of(queue_of(job_class)) }

    expect(unprocessed.map { |job_class| "#{job_class.name} (#{queue_of(job_class)})" }).to be_empty
  end

  it 'runs every recurring task in a queue that a worker processes' do
    tasks = YAML.load_file(Rails.root.join('config/recurring.yml'), aliases: true).fetch('production')
    unprocessed = tasks.reject do |key, options|
      pool_of(SolidQueue::RecurringTask.from_configuration(key, **options.symbolize_keys).queue_name.to_s)
    end

    expect(unprocessed.keys).to be_empty
  end

  it 'keeps media downloads and remote fetches away from the threads that deliver and process activities' do
    delivery_pool = pool_of(queue_of(SendActivityJob))
    fetch_jobs = [RemoteMediaDownloadJob, GenerateVideoThumbnailJob, AttachRemoteActorImagesJob, PrefetchRemoteAvatarJob,
                  CacheRemoteEmojiJob, FetchLinkPreviewJob, FetchQuotedObjectJob, ResolveMentionJob, FetchPinnedStatusJob,
                  FetchRemoteActorCountsJob, RefreshRemoteActorJob, BackfillRepliesJob, RemoteEmojiDiscoveryJob,
                  CacheCleanupJob, MigrateToR2Job]

    expect(delivery_pool).to include(queue_of(SendAcceptJob), queue_of(SendProfileUpdateJob))
    fetch_jobs.each do |job_class|
      expect(pool_of(queue_of(job_class))).not_to eq(delivery_pool), job_class.name
    end
  end

  it 'takes remote fetches before media downloads, and cleanup last' do
    expect(pool_of('media')).to eq(%w[pull media low_priority solid_queue_recurring])
  end
end
