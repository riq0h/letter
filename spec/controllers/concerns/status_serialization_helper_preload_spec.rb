# frozen_string_literal: true

require 'rails_helper'

# ページの投稿をまとめて先読みしてから直列化する(タイムライン・通知など)。
# 引用元の投稿は完全なStatusとして出す(Mastodon 4.5と同じ)ので、引用元とその作者も先読みに含める
RSpec.describe StatusSerializationHelper do
  let(:viewer) { create(:actor) }
  let(:harness) do
    user = viewer
    Class.new do
      include StatusSerializationHelper

      define_method(:current_user) { user }
      def params = {}
    end.new
  end
  let(:quoter) { create(:actor, :remote, domain: 'quoter.example', display_name: 'quoter') }
  let(:author) { create(:actor, :remote, domain: 'author.example', display_name: 'author') }

  def quote!(quoting, quoted)
    QuotePost.create!(actor: quoting.actor, object: quoting, quoted_object: quoted, ap_id: "#{quoting.ap_id}#quote")
  end

  # タイムラインと同じ関連を読み込み、まとめて先読みしてから直列化する
  def serialize_page(*statuses)
    page = ActivityPubObject.includes(Streaming::Renderer::STATUS_INCLUDES).find(statuses.map(&:id))
    harness.send(:preload_all_status_data, page)
    page.map { |status| harness.send(:serialized_status, status).as_json }
  end

  describe 'link previews' do
    it 'gives the card to every post whose first URL is the same' do
      url = 'https://news.example/articles/1'
      LinkPreview.create!(url: url, title: '記事の見出し')
      first = create(:activity_pub_object, :remote, actor: author, content: %(<p>読んだ <a href="#{url}">#{url}</a></p>))
      second = create(:activity_pub_object, :remote, actor: quoter, content: %(<p>これも <a href="#{url}">#{url}</a></p>))

      cards = serialize_page(first, second).pluck('card')

      expect(cards.map { |card| card&.fetch('url') }).to eq([url, url])
    end
  end

  describe 'quoted posts' do
    it 'returns the quoted post as a full status, sensitive and with its media' do
      quoted = create(:activity_pub_object, :remote, actor: author, sensitive: true, language: 'en')
      media = create(:media_attachment, actor: author, object: quoted)
      quoting = create(:activity_pub_object, :remote, actor: quoter)
      quote!(quoting, quoted)

      quote = serialize_page(quoting).first['quote']

      expect(quote['state']).to eq('accepted')
      expect(quote['quoted_status']).to include('id' => quoted.id.to_s, 'sensitive' => true, 'language' => 'en', 'reblog' => nil)
      expect(quote['quoted_status']['media_attachments'].pluck('id')).to eq([media.id.to_s])
    end

    it 'returns the poll of a quoted post' do
      quoted = create(:activity_pub_object, :remote, actor: author, object_type: 'Question')
      poll = create(:poll, object: quoted, options: [{ 'title' => 'はい', 'votes_count' => 3 }, { 'title' => 'いいえ', 'votes_count' => 1 }])
      quoting = create(:activity_pub_object, :remote, actor: quoter)
      quote!(quoting, quoted)

      quoted_poll = serialize_page(quoting).first.dig('quote', 'quoted_status', 'poll')

      expect(quoted_poll).to include('id' => poll.id.to_s, 'votes_count' => 4)
      expect(quoted_poll['options'].pluck('title')).to eq(%w[はい いいえ])
    end

    it "includes the quoted post's emojis and its author's emojis and last post date" do
      # ページの投稿と引用した人にも絵文字があり、絵文字の先読みのキャッシュができている
      quoter.update!(display_name: 'quoter :quoter_face:')
      author.update!(display_name: 'author :author_face:')
      %w[quoter_face page_mark].each { |code| create(:custom_emoji, :remote, shortcode: code, domain: 'quoter.example') }
      %w[author_face quoted_mark].each { |code| create(:custom_emoji, :remote, shortcode: code, domain: 'author.example') }
      quoted = create(:activity_pub_object, :remote, actor: author, content: '<p>引用される :quoted_mark:</p>',
                                                     published_at: Time.utc(2026, 11, 30, 12))
      quoting = create(:activity_pub_object, :remote, actor: quoter, content: '<p>引用する :page_mark:</p>')
      quote!(quoting, quoted)

      quoted_status = serialize_page(quoting).first.dig('quote', 'quoted_status')

      expect(quoted_status['emojis'].pluck('shortcode')).to eq(['quoted_mark'])
      expect(quoted_status['account']['emojis'].pluck('shortcode')).to eq(['author_face'])
      expect(quoted_status['account']['last_status_at']).to eq('2026-11-30')
    end

    it "shows the viewer's own state and the counts of the quoted post" do
      quoted = create(:activity_pub_object, :remote, actor: author, favourites_count: 2)
      create(:bookmark, actor: viewer, object: quoted)
      quoting = create(:activity_pub_object, :remote, actor: quoter)
      quote!(quoting, quoted)

      quoted_status = serialize_page(quoting).first.dig('quote', 'quoted_status')

      expect(quoted_status).to include('bookmarked' => true, 'favourited' => false, 'favourites_count' => 2, 'quotes_count' => 1)
    end

    it 'returns a quote inside the quoted post as a shallow quote' do
      innermost = create(:activity_pub_object, :remote, actor: create(:actor, :remote))
      quoted = create(:activity_pub_object, :remote, actor: author)
      quoting = create(:activity_pub_object, :remote, actor: quoter)
      quote!(quoted, innermost)
      quote!(quoting, quoted)

      expect(serialize_page(quoting).first.dig('quote', 'quoted_status', 'quote'))
        .to eq('state' => 'accepted', 'quoted_status_id' => innermost.id.to_s)
    end

    it 'stops at one level when two posts quote each other' do
      first = create(:activity_pub_object, :remote, actor: author)
      second = create(:activity_pub_object, :remote, actor: quoter)
      quote!(first, second)
      quote!(second, first)

      quotes = serialize_page(first, second).pluck('quote')

      expect(quotes.map { |quote| quote.dig('quoted_status', 'id') }).to eq([second.id.to_s, first.id.to_s])
      expect(quotes.map { |quote| quote.dig('quoted_status', 'quote') })
        .to eq([{ 'state' => 'accepted', 'quoted_status_id' => first.id.to_s },
                { 'state' => 'accepted', 'quoted_status_id' => second.id.to_s }])
    end

    it 'does not show a quoted post the viewer may not see' do
      quoted = create(:activity_pub_object, :remote, :private, actor: author)
      quoting = create(:activity_pub_object, :remote, actor: quoter)
      quote!(quoting, quoted)

      expect(serialize_page(quoting).first['quote']).to eq('state' => 'unauthorized', 'quoted_status' => nil)
    end

    it 'returns the full quoted post for a single post serialized without preloading' do
      quoted = create(:activity_pub_object, :remote, actor: author, sensitive: true)
      quoting = create(:activity_pub_object, :remote, actor: quoter)
      quote!(quoting, quoted)

      quoted_status = harness.send(:serialized_status, quoting).as_json.dig('quote', 'quoted_status')

      expect(quoted_status).to include('id' => quoted.id.to_s, 'sensitive' => true, 'quote' => nil)
    end
  end

  describe 'queries' do
    # 閲覧者は数える前に作っておく
    before { harness }

    def count_queries(&)
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
      count
    end

    # 引用元の投稿ごとに、別の作者・絵文字・タグ・メンション・リンク・メディア・返信先を持たせる
    def quoting_posts(count, prefix)
      Array.new(count) do |i|
        name = "#{prefix}#{i}"
        quoted_author = create(:actor, :remote, domain: "#{name}.example", display_name: ":#{name}_face:")
        %W[#{name}_face #{name}_mark].each { |code| create(:custom_emoji, :remote, shortcode: code, domain: "#{name}.example") }
        LinkPreview.create!(url: "https://news.example/#{name}", title: name)
        parent = create(:activity_pub_object, :remote, actor: quoted_author)
        quoted = create(:activity_pub_object, :remote, actor: quoted_author, in_reply_to_ap_id: parent.ap_id,
                                                       content: "<p>:#{name}_mark: ##{name} https://news.example/#{name}</p>")
        quoted.object_tags.create!(tag: Tag.find_or_create_by_display_name(name))
        quoted.mentions.create!(actor: create(:actor, :remote))
        create(:media_attachment, actor: quoted_author, object: quoted)
        quoting = create(:activity_pub_object, :remote, actor: quoter, content: '<p>:quoter_mark:</p>')
        quote!(quoting, quoted)
        quoting
      end
    end

    it 'does not query per quoted post or per quoted author' do
      one = quoting_posts(1, 'one')
      three = quoting_posts(3, 'three')
      statuses = nil
      # フィルタは最初に使うときに1回だけ読むので、数える前に読んでおく
      harness.send(:status_filter_matcher)

      queries = count_queries { statuses = serialize_page(*three) }

      expect(queries).to eq(count_queries { serialize_page(*one) })
      quoted = statuses.map { |status| status.dig('quote', 'quoted_status') }
      expect(quoted.map { |status| status['tags'].pluck('name') }).to eq([%w[three0], %w[three1], %w[three2]])
      expect(quoted.map { |status| status['mentions'].size }).to eq([1, 1, 1])
      expect(quoted.map { |status| status['emojis'].pluck('shortcode') }).to eq([%w[three0_mark], %w[three1_mark], %w[three2_mark]])
      expect(quoted.map { |status| status['account']['emojis'].pluck('shortcode') })
        .to eq([%w[three0_face], %w[three1_face], %w[three2_face]])
      expect(quoted.map { |status| status['card']&.fetch('title') }).to eq(%w[three0 three1 three2])
      expect(quoted.pluck('in_reply_to_id')).to all(be_present)
      expect(quoted.map { |status| status['account']['last_status_at'] }).to all(be_present)
    end
  end
end
