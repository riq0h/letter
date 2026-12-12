# frozen_string_literal: true

require 'rails_helper'

# 設定画面の絵文字の一覧: 並び順と読み方、有効・無効の絞り込み、操作の後に戻る一覧、まとめての操作の後のAPIの一覧、確認の表示
RSpec.describe 'Emoji list on the config page', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }

  before { post '/login', params: { username: user.username, password: 'correct-horse-battery' } }

  def local_emoji(shortcode, disabled: false)
    emoji = build(:custom_emoji, shortcode: shortcode, disabled: disabled)
    emoji.image.attach(io: StringIO.new('dummy'), filename: "#{shortcode}.png", content_type: 'image/png')
    emoji.tap(&:save!)
  end

  def remote_emoji(shortcode, **attributes)
    create(:custom_emoji, :remote, shortcode: shortcode, domain: 'emoji.example',
                                   image_url: "https://emoji.example/#{shortcode}.png", **attributes)
  end

  def listed_shortcodes
    response.parsed_body.css('span.font-mono').map(&:text)
  end

  it 'lists only the disabled emojis when asked to, and keeps the choice in the page links' do
    local_emoji('shown_one')
    51.times { |index| local_emoji("hidden_#{index}", disabled: true) }

    get '/config/custom_emojis', params: { tab: 'local', enabled: 'false' }

    expect(response.body).not_to include(':shown_one:')
    expect(response.body).to include('51件の絵文字')
    expect(response.body).to match(/href="[^"]*enabled=false[^"]*page=2|href="[^"]*page=2[^"]*enabled=false/)
  end

  it 'returns to the same list after disabling one emoji' do
    emoji = remote_emoji('blob_far')

    patch "/config/custom_emojis/#{emoji.id}/disable", params: { tab: 'remote', q: 'blob', page: '2' }

    expect(emoji.reload.disabled).to be(true)
    expect(response).to redirect_to('/config/custom_emojis?page=2&q=blob&tab=remote')
  end

  it 'shows the last remaining page after the only emoji of the last page is deleted' do
    51.times { |index| remote_emoji("blob_#{index}") }
    last = CustomEmoji.remote.order(id: :desc).last

    delete "/config/custom_emojis/#{last.id}", params: { tab: 'remote', page: '2' }
    follow_redirect!

    expect(request.fullpath).to include('page=2')
    expect(response.body).to include('50件の絵文字')
    expect(response.body).to include(':blob_')
  end

  it 'lists the newest emojis first on both tabs, page after page, even when they were stored at the same moment' do
    %w[local_old local_mid local_new].each { |shortcode| local_emoji(shortcode) }
    now = Time.current
    CustomEmoji.insert_all!(Array.new(55) do |index|
      { shortcode: "same_#{index}", domain: 'emoji.example', image_url: "https://emoji.example/#{index}.png",
        created_at: now, updated_at: now }
    end)
    CustomEmoji.update_all(created_at: now)

    get '/config/custom_emojis', params: { tab: 'local' }
    expect(listed_shortcodes).to eq(%w[:local_new: :local_mid: :local_old:])

    get '/config/custom_emojis', params: { tab: 'remote' }
    first_page = listed_shortcodes
    get '/config/custom_emojis', params: { tab: 'remote', page: '2' }

    expect(first_page + listed_shortcodes).to eq(Array.new(55) { |index| ":same_#{54 - index}:" })
  end

  # 他サーバの絵文字は受け取るたびに増える。一覧のたびに全部を読んで並べ替えると、その数に比例して遅くなる。
  # 他サーバのタブの一覧が並べ替えの一時 B-tree を使わない(全部を読んでから並べ替えない)ことと、
  # このサーバのタブの一覧が、他サーバの絵文字の数によらない索引から読む(表を全部読まない)ことを確かめる。
  # テストの DB には統計(sqlite_stat1)が無いので、このサーバのタブは統計が無いときの形を見ている
  it 'lists the emojis without reading and sorting all the emojis of other servers' do
    now = Time.current
    CustomEmoji.insert_all!(Array.new(300) do |index|
      { shortcode: "remote#{index}", domain: "s#{index % 30}.example", image_url: "https://s#{index % 30}.example/#{index}.png",
        created_at: now - (300 - index).seconds, updated_at: now }
    end)
    %w[local_a local_b].each { |shortcode| local_emoji(shortcode) }
    connection = ActiveRecord::Base.connection
    plan_of_list = lambda do |params|
      statements = []
      record = lambda do |*, payload|
        statements << [payload[:sql], payload[:binds]] if payload[:sql].match?(/\ASELECT "custom_emojis"\.\* FROM "custom_emojis" .*ORDER BY/)
      end
      ActiveSupport::Notifications.subscribed(record, 'sql.active_record') { get '/config/custom_emojis', params: params }
      expect(statements.size).to eq(1)
      sql, binds = statements.first
      connection.select_all("EXPLAIN QUERY PLAN #{sql}", 'EXPLAIN', binds).pluck('detail')
    end

    [{ tab: 'remote' }, { tab: 'remote', domain: 's3.example' }].each do |params|
      plan = plan_of_list.call(params)

      expect(listed_shortcodes.first).to eq(params[:domain] ? ':remote273:' : ':remote299:')
      expect(plan.grep(/\A(?:SEARCH|SCAN)\b/)).to contain_exactly(/\A(?:SEARCH|SCAN) custom_emojis\b/)
      expect(plan.grep(/TEMP B-TREE/)).to be_empty
    end

    plan = plan_of_list.call({ tab: 'local' })

    expect(listed_shortcodes).to match_array(%w[:local_a: :local_b:])
    expect(plan.grep(/\A(?:SEARCH|SCAN)\b/)).to contain_exactly(/\A(?:SEARCH|SCAN) custom_emojis USING (?:COVERING )?INDEX\b/)
  end

  it 'reads the images of the listed emojis together, however many emojis are listed' do
    attach_image = ->(emoji) { emoji.image.attach(io: StringIO.new('img'), filename: "#{emoji.shortcode}.png", content_type: 'image/png') }
    attach_image.call(remote_emoji('cached_0'))
    blob_reads = lambda do
      count = 0
      record = ->(*, payload) { count += 1 if payload[:sql].include?('FROM "active_storage_blobs"') }
      ActiveSupport::Notifications.subscribed(record, 'sql.active_record') { get '/config/custom_emojis', params: { tab: 'remote' } }
      count
    end
    with_one = blob_reads.call

    (1..4).each { |index| attach_image.call(remote_emoji("cached_#{index}")) }
    with_five = blob_reads.call

    expect(listed_shortcodes).to match_array(Array.new(5) { |index| ":cached_#{index}:" })
    expect(with_five).to eq(with_one)
  end

  # 他サーバの絵文字は受け取るたびに増え、数えたり読んだりするとその数に比例して時間がかかる。最初に開く
  # このサーバのタブでは、他サーバの絵文字を数えも読みもしない(件数は、開いているタブの一覧の上に出す)
  it 'opens the tab of this server without counting or reading the emojis of other servers' do
    local_emoji('local_one')
    3.times { |index| remote_emoji("blob_#{index}") }
    queries = []
    record = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "custom_emojis"') }

    ActiveSupport::Notifications.subscribed(record, 'sql.active_record') { get '/config/custom_emojis' }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('1件の絵文字')
    expect(queries).not_to be_empty
    expect(queries).to all(include('"custom_emojis"."domain" IS NULL'))
  end

  it 'drops deleted emojis from the API list right after a bulk deletion' do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    emoji = local_emoji('going_away')
    get '/api/v1/custom_emojis'
    expect(response.parsed_body.pluck('shortcode')).to include('going_away')

    post '/config/custom_emojis/bulk_action', params: { action_type: 'delete', emoji_ids: [emoji.id], tab: 'local' }
    get '/api/v1/custom_emojis'

    expect(response.parsed_body.pluck('shortcode')).not_to include('going_away')
  end

  it 'asks before copying a remote emoji and before deleting a relay' do
    remote_emoji('blob_copy')
    Relay.create!(inbox_url: 'https://relay.example/inbox', state: 'idle')

    get '/config/custom_emojis', params: { tab: 'remote' }
    copy_form = response.body[/<form[^>]*copy_remote[^>]*>/]
    expect(copy_form).to match(/data-turbo-confirm="[^"]*blob_copy/)

    get '/config/relays'
    expect(response.body).to match(/<form[^>]*data-turbo-confirm=/)
  end
end
