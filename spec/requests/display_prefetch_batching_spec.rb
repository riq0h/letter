# frozen_string_literal: true

require 'rails_helper'

# 一覧を表示したときに、取り込んでいない他サーバのアバターと絵文字について積む先回りのジョブ。
# 要求の終わりにまとめて印を付けて積み、件数が増えてもキャッシュとキューへの往復が増えない
RSpec.describe 'Prefetch jobs requested while rendering', :memory_cache, type: :request do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:prefetch_jobs) { [PrefetchRemoteAvatarJob, CacheRemoteEmojiJob] }
  let(:tag) { Tag.find_or_create_by_display_name('photo') }

  let!(:authors) do
    Array.new(6) do |i|
      domain = "remote#{i}.example"
      create(:actor, :remote, username: "kai#{i}", domain: domain, ap_id: "https://#{domain}/users/kai#{i}",
                              inbox_url: "https://#{domain}/users/kai#{i}/inbox",
                              raw_data: { 'icon' => { 'url' => "https://media.#{domain}/avatars/#{i}.png" } }.to_json)
    end
  end
  let!(:emojis) do
    authors.each_with_index.map do |author, i|
      create(:custom_emoji, :remote, shortcode: "blob#{i}", domain: author.domain,
                                     image_url: "https://media.#{author.domain}/emoji/blob#{i}.png", skip_image_prefetch: true)
    end
  end

  before do
    authors.each_with_index do |author, i|
      post = create(:activity_pub_object, :remote, actor: author, content: "<p>hello :blob#{i}: #photo</p>")
      ObjectTag.create!(object: post, tag: tag)
    end
    # 同じアカウントの投稿がもう1つあっても、積むのは1つ
    second = create(:activity_pub_object, :remote, actor: authors.first, content: '<p>again :blob0: #photo</p>')
    ObjectTag.create!(object: second, tag: tag)
    clear_enqueued_jobs
  end

  # 印を1件ずつ読んだ回数・書いた回数、印をまとめて読んだ回数、2つのジョブを1件ずつ積んだ回数、まとめて積んだ回数
  def round_trips(&)
    counts = { mark_reads: 0, mark_writes: 0, bulk_mark_reads: 0, job_enqueues: 0, bulk_enqueues: 0 }
    callback = lambda do |name, *, payload|
      kind = round_trip_kind(name, payload)
      counts[kind] += 1 if kind
    end
    events = /\A(cache_(read|exist\?|write|read_multi)\.active_support|enqueue(_all)?\.active_job)\z/
    ActiveSupport::Notifications.subscribed(callback, events, &)
    counts
  end

  def round_trip_kind(name, payload)
    case name
    when 'cache_read.active_support', 'cache_exist?.active_support' then :mark_reads if mark_key?(payload[:key])
    when 'cache_write.active_support' then :mark_writes if mark_key?(payload[:key])
    when 'cache_read_multi.active_support' then :bulk_mark_reads if Array(payload[:key]).any? { |key| mark_key?(key) }
    when 'enqueue.active_job' then :job_enqueues if prefetch_jobs.include?(payload[:job].class)
    when 'enqueue_all.active_job' then :bulk_enqueues if payload[:jobs].any? { |job| prefetch_jobs.include?(job.class) }
    end
  end

  def mark_key?(key)
    key.to_s.match?(/(avatar_check|emoji_img_cache):/)
  end

  def bulk_round_trips
    { mark_reads: 0, mark_writes: 0, bulk_mark_reads: 1, job_enqueues: 0, bulk_enqueues: 1 }
  end

  def enqueued_prefetches
    enqueued_jobs.select { |job| prefetch_jobs.include?(job[:job]) }.map { |job| [job[:job], job[:args].first] }
  end

  def expected_prefetches
    authors.map { |author| [PrefetchRemoteAvatarJob, author.id] } + emojis.map { |emoji| [CacheRemoteEmojiJob, emoji.id] }
  end

  it 'enqueues one check per account and one caching per emoji, all at once at the end of an API request' do
    counts = round_trips { get '/api/v1/timelines/public' }

    expect(response).to have_http_status(:ok)
    expect(enqueued_prefetches).to match_array(expected_prefetches)
    expect(enqueued_jobs.select { |job| job[:job] == PrefetchRemoteAvatarJob }.pluck(:priority).uniq).to eq([10])
    expect(counts).to eq(bulk_round_trips)
  end

  it 'does not enqueue them again on the next request' do
    get '/api/v1/timelines/public'
    clear_enqueued_jobs

    get '/api/v1/timelines/public'

    expect(response).to have_http_status(:ok)
    expect(enqueued_prefetches).to be_empty
  end

  it 'keeps the account checks and the emoji caching for their own intervals' do
    get '/api/v1/timelines/public'
    clear_enqueued_jobs

    travel(ActorImageProcessor::AVATAR_CHECK_INTERVAL + 1.minute) { get '/api/v1/timelines/public' }

    expect(response).to have_http_status(:ok)
    expect(enqueued_prefetches).to match_array(authors.map { |author| [PrefetchRemoteAvatarJob, author.id] })
  end

  it 'enqueues them all at once for a web page too' do
    counts = round_trips { get tag_path('photo') }

    expect(response).to have_http_status(:ok)
    expect(enqueued_prefetches).to match_array(expected_prefetches)
    expect(counts).to eq(bulk_round_trips)
  end

  it 'still answers when the jobs cannot be enqueued' do
    allow(ActiveJob).to receive(:perform_all_later).and_raise(ActiveRecord::StatementTimeout)

    get '/api/v1/timelines/public'

    expect(ActiveJob).to have_received(:perform_all_later)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.size).to eq(7)
  end
end
