# frozen_string_literal: true

require 'rails_helper'

# 本文の絵文字は、ショートコードごとに引かずにまとめて読む。選ぶ順(指定ドメイン → ローカル → 他ドメイン)は変わらない。
# 同名の絵文字がたくさんのサーバにあっても、全サーバ分は読まない
RSpec.describe EmojiPresenter do
  def queries_during(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
    count
  end

  def remote_emoji(shortcode, domain)
    create(:custom_emoji, :remote, shortcode: shortcode, domain: domain, image_url: "https://#{domain}/emoji/#{shortcode}.png")
  end

  def emoji_text(count)
    (1..count).map { |i| ":blob#{i}:" }.join(' ')
  end

  def image_sources(html)
    Nokogiri::HTML5.fragment(html).css('img').map { |img| img['src'] }
  end

  before do
    (1..6).each do |i|
      remote_emoji("blob#{i}", 'own.example') if i.odd?
      remote_emoji("blob#{i}", 'other.example')
    end
  end

  it 'reads the emojis of a text with the same number of queries however many emojis it has' do
    few = queries_during { described_class.present_with_emojis(emoji_text(2), domain: 'own.example') }
    many = queries_during { described_class.present_with_emojis(emoji_text(6), domain: 'own.example') }

    expect(many).to eq(few)
  end

  it 'still prefers the emoji of the given domain, then one of another server' do
    html = described_class.present_with_emojis(emoji_text(2), domain: 'own.example')

    expect(image_sources(html)).to eq(%w[https://own.example/emoji/blob1.png https://other.example/emoji/blob2.png])
  end

  # APIの絵文字の先読み(StatusSerializationHelper#preload_emojis_data)と同じく、いちばん古いものを選ぶ
  it 'picks the oldest of the emojis of the same name on other servers' do
    oldest = remote_emoji('parrot', 'zulu.example')
    remote_emoji('parrot', 'alpha.example')
    remote_emoji('parrot', 'bravo.example')

    expect(described_class.extract_emojis_from(':parrot:')).to eq([oldest])
    expect(image_sources(described_class.present_with_emojis(':parrot:'))).to eq(['https://zulu.example/emoji/parrot.png'])
  end
end
