# frozen_string_literal: true

require 'rails_helper'

# 公開ページの投稿カード。絵文字は投稿者のサーバの版を出し、他サーバの投稿の名前と日時は相手のサーバの
# ページを開く。リンクのプレビューの文字は、ERBのエスケープだけで出す
RSpec.describe 'Post cards on the public pages', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) do
    create(:actor, :remote, username: 'bob', domain: 'remote.example', ap_id: 'https://remote.example/users/bob',
                            inbox_url: 'https://remote.example/users/bob/inbox')
  end

  def create_local_emoji(shortcode)
    emoji = build(:custom_emoji, :local, shortcode: shortcode)
    emoji.image.attach(io: StringIO.new('dummy'), filename: "#{shortcode}.png", content_type: 'image/png')
    emoji.tap(&:save!)
  end

  describe 'custom emojis in the text' do
    # このサーバにも同じ名前の絵文字がある
    let!(:local_emoji) { create_local_emoji('blobcat') }

    before do
      create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'remote.example',
                                     image_url: 'https://remote.example/emoji/blobcat.png')
      boosted = create(:activity_pub_object, :remote, actor: author, content: '<p>hello :blobcat:</p>')
      Reblog.create!(actor: owner, object: boosted)
    end

    it 'shows the emoji of the server of the author in a boosted post on the profile page' do
      get profile_path(owner.username)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.css('.post-card-content-text img.custom-emoji').pluck('src')).to eq(['https://remote.example/emoji/blobcat.png'])
    end

    it 'shows the emoji of this server in a post of this server' do
      create(:activity_pub_object, actor: owner, content: 'mine :blobcat:')

      get profile_path(owner.username)

      expect(response.parsed_body.css('.post-card-content-text img.custom-emoji').pluck('src'))
        .to contain_exactly(local_emoji.image_url, 'https://remote.example/emoji/blobcat.png')
    end
  end

  describe 'links of the name and the time on the tag page' do
    let(:tag) { Tag.find_or_create_by_display_name('photo') }

    it 'opens the pages on the server of the author for a post of another server' do
      remote_post = create(:activity_pub_object, :remote, actor: author, content: '<p>sunset #photo</p>',
                                                          url: 'https://remote.example/@bob/1')
      ObjectTag.create!(object: remote_post, tag: tag)

      get tag_path('photo')

      expect(response).to have_http_status(:ok)
      links = response.parsed_body.css('article a').pluck('href')
      expect(links).to include('https://remote.example/users/bob', 'https://remote.example/@bob/1')
      expect(links).not_to include('/@bob', "/@bob/#{remote_post.id}")
    end

    it 'opens the pages on this server for a post of this server' do
      local_post = create(:activity_pub_object, actor: owner, content: 'morning #photo')

      get tag_path('photo')

      expect(response.parsed_body.css('article a').pluck('href')).to include('/@owner', "/@owner/#{local_post.id}")
    end
  end

  describe 'link previews' do
    before do
      LinkPreview.create!(url: 'https://news.example/article', title: "Don't Panic: Q&A", site_name: 'Q&A Times',
                          description: 'Tips & "tricks" <for> everyone')
    end

    it 'shows the title, the site name and the description as they are written' do
      create(:activity_pub_object, actor: owner, content: 'Read https://news.example/article')

      get root_path

      text = response.parsed_body.at_css('article').text
      expect(text).to include("Don't Panic: Q&A", 'Q&A Times', 'Tips & "tricks" <for> everyone')
      expect(text).not_to include('&amp;', '&#39;', '&quot;', '&lt;')
    end
  end
end
