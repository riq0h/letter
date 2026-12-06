# frozen_string_literal: true

require 'rails_helper'

# Webページ・埋め込み・フィードでも、注意書き(CW)のある投稿の中身と、閲覧注意のメディアを隠す。
# MastodonのWeb画面と同じく、注意書きは押して開くまで本文・引用・メディアを出さず、
# 閲覧注意のメディアは覆いの下に置く。リンクカード(OGP)には本文も画像も出さない
RSpec.describe 'Content warnings on web pages', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) { create(:actor, :remote, username: 'kana', display_name: 'Kana') }
  let(:warning) { '映画の結末に触れています' }
  let(:body) { '最後に主人公は故郷へ帰る' }
  let(:image_url) { 'https://files.remote.example.com/still.jpg' }
  # 閉じたままの注意書きの折りたたみと、閉じたままの閲覧注意の覆い
  let(:folded) { 'details.post-cw:not([open])' }
  let(:covered) { 'details.post-sensitive:not([open])' }

  def attach_image(post, url: image_url, blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj')
    create(:media_attachment, actor: post.actor, object: post, remote_url: url, blurhash: blurhash)
  end

  def html
    response.parsed_body
  end

  # 中身が、どれも selector に合う要素の中にある
  def all_inside?(nodes, selector)
    nodes.any? && nodes.all? { |node| node.ancestors(selector).any? }
  end

  def texts(text)
    html.xpath("//body//text()[contains(., '#{text}')]")
  end

  def images(url)
    html.css("img[src=\"#{url}\"]")
  end

  # 注意書きと「続きを読む」だけが見え、本文(と画像)は閉じた折りたたみの中にある
  def expect_folded(image: nil)
    summary = html.css("#{folded} > summary").map(&:text).find { |text| text.include?(warning) }
    expect(summary).to include('続きを読む')
    expect(summary).not_to include(body)
    expect(all_inside?(texts(body), folded)).to be(true)
    return if image.nil?

    expect(all_inside?(images(image), "#{folded} #{covered}")).to be(true)
  end

  describe 'post cards' do
    it 'folds the text and media of a post with a content warning on the top page' do
      attach_image(create(:activity_pub_object, actor: owner, summary: warning, content: body))

      get root_path

      expect_folded(image: image_url)
    end

    it 'folds a boosted post with a content warning on the top page, leaving the reply count visible' do
      boosted = create(:activity_pub_object, :remote, actor: author, summary: warning, content: "<p>#{body}</p>")
      boosted.update_column(:replies_count, 7)
      Reblog.create!(actor: owner, object: boosted)

      get root_path

      expect_folded
      reply_count = html.xpath("//article//span[normalize-space(.)='7']")
      expect(reply_count).to be_present
      expect(reply_count.first.ancestors('details')).to be_empty
    end

    it 'folds a post with a content warning on the profile page' do
      attach_image(create(:activity_pub_object, actor: owner, summary: warning, content: body))

      get profile_path(owner.username)

      expect_folded(image: image_url)
    end

    it 'covers sensitive media without a content warning and draws the blurhash on the cover' do
      tag = create(:tag, name: 'photo')
      post = create(:activity_pub_object, :remote, actor: author, sensitive: true, content: '<p>今日の一枚 #photo</p>')
      attach_image(post)
      ObjectTag.create!(object: post, tag: tag)

      get tag_path('photo')

      cover = html.at_css("#{covered} > summary")
      expect(cover.text).to include('閲覧注意', 'クリックして表示')
      expect(cover.at_css('img.post-sensitive-blur')['src']).to start_with('data:image/bmp;base64,')
      expect(all_inside?(images(image_url), covered)).to be(true)
      expect(html.at_css('details.post-cw')).to be_nil
      expect(texts('今日の一枚')).to be_present
    end

    it 'shows a plain cover when the media has no blurhash of its own' do
      attach_image(create(:activity_pub_object, actor: owner, sensitive: true, content: body),
                   blurhash: BlurhashGenerator::PLACEHOLDER)

      get profile_path(owner.username)

      expect(html.at_css("#{covered} > summary").text).to include('閲覧注意')
      expect(html.at_css('details.post-sensitive img.post-sensitive-blur')).to be_nil
      expect(all_inside?(images(image_url), covered)).to be(true)
    end

    it 'shows other posts and their media as they are' do
      attach_image(create(:activity_pub_object, actor: owner, content: body))

      get root_path

      expect(html.at_css('details.post-cw, details.post-sensitive')).to be_nil
      expect(texts(body)).to be_present
      expect(images(image_url)).to be_present
    end

    it 'leaves out the link preview image of a sensitive post' do
      LinkPreview.create!(url: 'https://news.example/article', title: '記事の題名', image: 'https://news.example/ogp.jpg')
      tag = create(:tag, name: 'news')
      post = create(:activity_pub_object, :remote, actor: author, sensitive: true,
                                                   content: '<p><a href="https://news.example/article">https://news.example/article</a> #news</p>')
      ObjectTag.create!(object: post, tag: tag)

      get tag_path('news')

      expect(texts('記事の題名')).to be_present
      expect(response.body).not_to include('https://news.example/ogp.jpg')
    end

    it 'covers the sensitive media of a quoted post' do
      quoted = create(:activity_pub_object, :remote, actor: author, sensitive: true, content: '<p>描いた絵です</p>')
      attach_image(quoted, url: 'https://files.remote.example.com/drawing.jpg')
      post = create(:activity_pub_object, actor: owner, content: 'すてき')
      QuotePost.create!(actor: owner, object: post, quoted_object: quoted, ap_id: "#{post.ap_id}#quote")

      get post_html_path(owner.username, post.id)

      expect(all_inside?(images('https://files.remote.example.com/drawing.jpg'), ".post-card-quote #{covered}")).to be(true)
    end

    it 'shows the content warning as plain text' do
      create(:activity_pub_object, actor: owner, summary: "<b>#{warning}</b>", content: body)

      get root_path

      summary = html.at_css('details.post-cw > summary')
      expect(summary.text).to include("<b>#{warning}</b>")
      expect(summary.at_css('b')).to be_nil
    end
  end

  describe 'post page' do
    it 'folds the post and describes it by the content warning in the link card' do
      post = create(:activity_pub_object, actor: owner, summary: warning, content: body)
      attach_image(post)

      get post_html_path(owner.username, post.id)

      expect_folded(image: image_url)
      expect(html.at_css('meta[name="description"]')['content']).to eq("添付: 1枚の画像 · 閲覧注意: #{warning}")
      expect(html.at_css('meta[property="og:description"]')['content']).to eq("添付: 1枚の画像 · 閲覧注意: #{warning}")
      expect(html.at_css('meta[property="og:image"]')).to be_nil
      expect(html.at_css('meta[name="twitter:card"]')['content']).to eq('summary')
    end

    it 'does not use a sensitive image for the link card' do
      post = create(:activity_pub_object, actor: owner, sensitive: true, content: body)
      attach_image(post)

      get post_html_path(owner.username, post.id)

      expect(html.at_css('meta[name="description"]')['content']).to eq(body)
      expect(html.at_css('meta[property="og:image"]')).to be_nil
    end

    it 'does not use the image of a post with a content warning that is not marked sensitive' do
      post = create(:activity_pub_object, actor: owner, summary: warning, content: body)
      post.update_column(:sensitive, false)
      attach_image(post)

      get post_html_path(owner.username, post.id)

      expect(html.at_css('meta[property="og:image"]')).to be_nil
      expect(all_inside?(images(image_url), folded)).to be(true)
      expect(html.at_css('details.post-sensitive')).to be_nil
    end

    it 'keeps the image of a post that is not sensitive for the link card' do
      post = create(:activity_pub_object, actor: owner, content: body)
      attach_image(post)

      get post_html_path(owner.username, post.id)

      expect(html.at_css('meta[property="og:image"]')['content']).to eq(image_url)
      expect(html.at_css('meta[name="description"]')['content']).to eq(body)
    end

    it 'folds a reply with a content warning' do
      post = create(:activity_pub_object, actor: owner, content: '感想を書きました')
      create(:activity_pub_object, :remote, actor: author, in_reply_to_ap_id: post.ap_id, summary: warning, content: "<p>#{body}</p>")

      get post_html_path(owner.username, post.id)

      expect_folded
    end

    it 'folds the embedded post' do
      post = create(:activity_pub_object, actor: owner, summary: warning, content: body)
      attach_image(post)

      get embed_post_path(owner.username, post.id)

      expect_folded(image: image_url)
    end
  end

  describe 'feeds' do
    before { create(:activity_pub_object, actor: owner, summary: warning, content: body, published_at: 1.hour.ago) }

    it 'puts the content warning in the title and before the text of the RSS item' do
      get "/@#{owner.username}.rss"

      item = Nokogiri::XML(response.body).at_xpath('//item')
      expect(item.at_xpath('title').text).to eq(warning)
      expect(item.at_xpath('description').text.strip).to start_with("<p><strong>閲覧注意:</strong> #{warning}</p><hr>")
      expect(item.at_xpath('description').text).to include(body)
    end

    it 'puts the content warning in the title and before the text of the Atom entry' do
      get '/local.atom'

      entry = Nokogiri::XML(response.body).remove_namespaces!.at_xpath('//entry')
      expect(entry.at_xpath('title').text).to eq(warning)
      expect(entry.at_xpath('content').text).to start_with("<p><strong>閲覧注意:</strong> #{warning}</p><hr>")
      expect(entry.at_xpath('content').text).to include(body)
    end
  end
end
