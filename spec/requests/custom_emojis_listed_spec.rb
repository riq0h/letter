# frozen_string_literal: true

require 'rails_helper'

# GET /api/v1/custom_emojis は、このサーバの有効な絵文字のうち、ピッカーに出すものだけを返す(Mastodonの CustomEmoji.listed)
RSpec.describe 'GET /api/v1/custom_emojis', type: :request do
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def create_local_emoji(shortcode, **attrs)
    emoji = build(:custom_emoji, :local, shortcode: shortcode, **attrs)
    emoji.image.attach(io: StringIO.new('dummy'), filename: "#{shortcode}.png", content_type: 'image/png')
    emoji.tap(&:save!)
  end

  def shortcodes
    response.parsed_body.pluck('shortcode')
  end

  it 'leaves out emojis hidden from the picker' do
    create_local_emoji('blobtea')
    create_local_emoji('blobsecret', visible_in_picker: false)
    create(:custom_emoji, :remote, shortcode: 'remotetea')

    get '/api/v1/custom_emojis'

    expect(shortcodes).to eq(['blobtea'])
  end

  it 'keeps the cached list when an emoji of another server is stored, and refreshes it for a local emoji' do
    create_local_emoji('blobtea')
    get '/api/v1/custom_emojis'

    create(:custom_emoji, :remote, shortcode: 'remotetea')
    expect(cache.exist?(CustomEmoji::API_CACHE_KEY)).to be(true)

    create_local_emoji('blobcoffee')
    expect(cache.exist?(CustomEmoji::API_CACHE_KEY)).to be(false)

    get '/api/v1/custom_emojis'
    expect(shortcodes).to eq(%w[blobcoffee blobtea])
  end

  # 他サーバの絵文字は受け取るたびに増える。他サーバの絵文字も載る索引や表を全部読むと、一覧を作り直すたびに
  # その数に比例して遅くなる。このサーバの絵文字だけの部分索引から読むことを確かめる
  it 'reads only the emojis of this server, however many emojis of other servers are stored' do
    create_local_emoji('blobtea')
    now = Time.current
    CustomEmoji.insert_all!(Array.new(300) do |i|
      { shortcode: "remote#{i}", domain: "s#{i % 30}.example", image_url: "https://s#{i % 30}.example/#{i}.png",
        created_at: now, updated_at: now }
    end)
    statements = []
    record = lambda do |*, payload|
      statements << [payload[:sql], payload[:binds]] if payload[:sql].match?(/FROM "custom_emojis" WHERE .*"domain" IS NULL/)
    end

    ActiveSupport::Notifications.subscribed(record, 'sql.active_record') { get '/api/v1/custom_emojis' }

    expect(shortcodes).to eq(['blobtea'])
    expect(statements.size).to eq(1)
    sql, binds = statements.first
    connection = ActiveRecord::Base.connection
    plan = connection.select_all("EXPLAIN QUERY PLAN #{sql}", 'EXPLAIN', binds).pluck('detail')
    expect(plan.grep(/\A(?:SEARCH|SCAN)\b/)).to contain_exactly(/\A(?:SEARCH|SCAN) custom_emojis USING (?:COVERING )?INDEX \S+/)
    index_name = plan.join("\n")[/custom_emojis USING (?:COVERING )?INDEX (\S+)/, 1]
    index_sql = connection.select_value("SELECT sql FROM sqlite_master WHERE type = 'index' AND name = #{connection.quote(index_name)}")
    expect(index_sql).to match(/WHERE\s+"?domain"?\s+IS\s+NULL\b/i)
  end
end
