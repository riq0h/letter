# frozen_string_literal: true

require 'rails_helper'

# 公開のWebページは、検索エンジン向けの構造化データ(schema.org のJSON-LD)を出す。
# プロフィールのページは ProfilePage・Person、投稿のページは SocialMediaPosting(Mastodonと同じ型と項目)
RSpec.describe 'Structured data on the web pages', type: :request do
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:domain) { Rails.application.config.activitypub.domain }
  let(:owner) do
    create(:actor, username: 'owner', local: true, display_name: '店番', note: '文具店の記録', password: 'correct-horse-battery',
                   followers_count: 12, following_count: 3)
  end
  let(:kana) { create(:actor, :remote, username: 'kana') }

  before { allow(LinkPreview).to receive(:for_display) }

  def own_post(**attrs)
    create(:activity_pub_object, actor: owner, **attrs)
  end

  def structured_data_scripts
    response.parsed_body.css('script[type="application/ld+json"]')
  end

  # ページの構造化データ(1つだけのはず)
  def structured_data
    expect(response).to have_http_status(:ok)
    expect(structured_data_scripts.size).to eq(1)
    JSON.parse(structured_data_scripts.first.text)
  end

  def post_page_data(post)
    get post_html_path(owner.username, post.id)
    structured_data
  end

  def counters(list)
    list.to_h { |counter| [counter['interactionType'], counter['userInteractionCount']] }
  end

  describe 'the profile page' do
    it 'describes the account as a ProfilePage with a Person' do
      own_post
      owner.update_posts_count!

      get profile_path(owner.username)
      data = structured_data

      expect(data).to include('@context' => 'https://schema.org', '@type' => 'ProfilePage',
                              'datePublished' => owner.created_at.iso8601, 'dateModified' => owner.reload.updated_at.iso8601)
      expect(data['mainEntity']).to include(
        '@type' => 'Person', 'name' => '店番', 'alternateName' => "owner@#{domain}", 'identifier' => "owner@#{domain}",
        'description' => '文具店の記録', 'url' => "#{base_url}/@owner", 'image' => a_string_starting_with('http')
      )
      expect(counters(data['mainEntity']['interactionStatistic'])).to eq('https://schema.org/FollowAction' => 12)
      expect(counters(data['mainEntity']['agentInteractionStatistic']))
        .to eq('https://schema.org/WriteAction' => 1, 'https://schema.org/FollowAction' => 3)
    end

    it 'uses the username as the name of an account without a display name' do
      owner.update!(display_name: nil)

      get profile_path(owner.username)

      expect(structured_data['mainEntity']['name']).to eq('owner')
    end
  end

  describe 'a post page' do
    it 'describes the post as a SocialMediaPosting with its text, counts and author' do
      post = own_post(content: '<p>新しいインクが届いた</p>', favourites_count: 4, reblogs_count: 2, replies_count: 0)

      data = post_page_data(post)

      expect(data).to include(
        '@context' => 'https://schema.org', '@type' => 'SocialMediaPosting', 'url' => "#{base_url}/@owner/#{post.id}",
        'datePublished' => post.published_at.iso8601, 'dateModified' => nil, 'text' => '<p>新しいインクが届いた</p>'
      )
      expect(counters(data['interactionStatistic'])).to eq(
        'https://schema.org/LikeAction' => 4, 'https://schema.org/ShareAction' => 2, 'https://schema.org/ReplyAction' => 0
      )
      expect(data['author']).to include('@type' => 'Person', 'name' => '店番', 'identifier' => "owner@#{domain}",
                                        'url' => "#{base_url}/@owner")
      expect(data.keys).not_to include('image', 'video', 'audio', 'sharedContent', 'parentItem')
    end

    it 'carries the time of the last edit' do
      post = own_post(edited_at: Time.zone.parse('2026-03-04 05:06:07'))

      expect(post_page_data(post)['dateModified']).to eq(post.edited_at.iso8601)
    end

    it 'lists the attachments by kind and leaves out documents' do
      post = own_post
      create(:media_attachment, actor: owner, object: post, remote_url: 'https://media.example/ink.jpg', description: 'インクの瓶')
      video = create(:media_attachment, :video, actor: owner, object: post, remote_url: 'https://media.example/pen.mp4',
                                                description: '試し書き')
      audio = create(:media_attachment, :audio, actor: owner, object: post, remote_url: 'https://media.example/shop.mp3',
                                                description: nil)
      create(:media_attachment, actor: owner, object: post, media_type: 'document', remote_url: 'https://media.example/list.pdf')

      data = post_page_data(post)

      expect(data['image']).to eq([{ '@type' => 'ImageObject', 'contentUrl' => 'https://media.example/ink.jpg',
                                     'thumbnailUrl' => 'https://media.example/ink.jpg', 'description' => 'インクの瓶',
                                     'width' => 640, 'height' => 480 }])
      expect(data['video']).to eq([{ '@type' => 'VideoObject', 'uploadDate' => video.created_at.iso8601,
                                     'contentUrl' => 'https://media.example/pen.mp4', 'name' => '試し書き' }])
      expect(data['audio']).to eq([{ '@type' => 'AudioObject', 'uploadDate' => audio.created_at.iso8601,
                                     'contentUrl' => 'https://media.example/shop.mp3', 'name' => nil }])
      expect(data.to_json).not_to include('list.pdf')
    end

    it 'keeps the page intact when the text has a closing script tag' do
      post = own_post(content: '<p>&lt;/script&gt;</p></script><script>alert(1)</script><!-- & -->')

      data = post_page_data(post)

      expect(data['text']).to eq(post.content)
      # script の中身(最初の </script> まで)に、生の <・>・& が無い
      raw = response.body[/<script type="application\/ld\+json">(.*?)<\/script>/m, 1]
      expect(raw).to include('alert(1)')
      expect(raw).not_to match(/[<>&]/)
    end

    it 'is not put on the embedded page' do
      get embed_post_path(owner.username, own_post.id)

      expect(response).to have_http_status(:ok)
      expect(structured_data_scripts).to be_empty
    end
  end

  describe 'a reply' do
    def reply_to_ap_id(ap_id)
      own_post(in_reply_to_ap_id: ap_id, content: '<p>返信の本文</p>')
    end

    it 'points to the own public parent by the address of its page' do
      parent = own_post(visibility: 'unlisted')

      data = post_page_data(reply_to_ap_id(parent.ap_id))

      expect(data['parentItem']).to eq('@type' => 'SocialMediaPosting', 'url' => "#{base_url}/@owner/#{parent.id}")
      expect(data['text']).to eq('<p>返信の本文</p>')
    end

    it 'points to the page of a public post on another server' do
      parent = create(:activity_pub_object, :remote, actor: kana, url: 'https://remote.example.com/@kana/7')

      expect(post_page_data(reply_to_ap_id(parent.ap_id))['parentItem'])
        .to eq('@type' => 'SocialMediaPosting', 'url' => 'https://remote.example.com/@kana/7')
    end

    it 'points to a parent that is not stored on this server by its address' do
      expect(post_page_data(reply_to_ap_id('https://remote.example.com/notes/unknown'))['parentItem'])
        .to eq('@type' => 'SocialMediaPosting', 'url' => 'https://remote.example.com/notes/unknown')
    end

    it 'does not point to an unstored parent whose address is not http(s)' do
      data = post_page_data(reply_to_ap_id('javascript:alert(1)'))

      expect(data.keys).not_to include('parentItem')
      expect(data.to_json).not_to include('javascript:')
    end

    it 'does not point to a parent the visitors cannot open' do
      followers_only = own_post(visibility: 'private')
      direct = create(:activity_pub_object, :remote, actor: kana, visibility: 'direct', url: 'https://remote.example.com/@kana/8')

      [followers_only, direct].each do |parent|
        data = post_page_data(reply_to_ap_id(parent.ap_id))

        expect(data.keys).not_to include('parentItem')
        expect(response.body).not_to include(parent.ap_id)
      end
      expect(response.body).not_to include('https://remote.example.com/@kana/8')
    end

    it 'does not list the replies shown under the post' do
      post = own_post
      create(:activity_pub_object, :remote, actor: kana, in_reply_to_ap_id: post.ap_id, content: '<p>届いた返信の本文</p>')

      data = post_page_data(post)

      expect(response.body).to include('届いた返信の本文')
      expect(data.to_json).not_to include('届いた返信の本文')
      expect(counters(data['interactionStatistic'])['https://schema.org/ReplyAction']).to eq(1)
    end
  end

  describe 'shared content' do
    it 'points to the quoted post' do
      quoted = create(:activity_pub_object, :remote, actor: kana, url: 'https://remote.example.com/@kana/9')
      post = own_post
      create(:quote_post, object: post, quoted_object: quoted, actor: owner)

      expect(post_page_data(post)['sharedContent']).to eq('@type' => 'SocialMediaPosting', 'url' => 'https://remote.example.com/@kana/9')
    end

    it 'does not point to a quoted post the visitors cannot open' do
      quoted = create(:activity_pub_object, :remote, actor: kana, visibility: 'private', url: 'https://remote.example.com/@kana/10')
      post = own_post
      create(:quote_post, object: post, quoted_object: quoted, actor: owner)

      expect(post_page_data(post).keys).not_to include('sharedContent')
      expect(response.body).not_to include('https://remote.example.com/@kana/10')
    end

    it 'points to the page of the link preview shown on the post' do
      allow(LinkPreview).to receive(:for_display).with('https://news.example/article')
                                                 .and_return(LinkPreview.new(url: 'https://news.example/article', title: '記事'))

      data = post_page_data(own_post(content: '<p>読んだ https://news.example/article</p>'))

      expect(data['sharedContent']).to eq('@type' => 'WebPage', 'url' => 'https://news.example/article')
      expect(LinkPreview).to have_received(:for_display).once
    end
  end

  describe 'posts that are not for everyone' do
    it 'does not carry the text, attachments or link of a post with a content warning' do
      allow(LinkPreview).to receive(:for_display).and_return(LinkPreview.new(url: 'https://news.example/spoiler', title: '結末'))
      post = own_post(summary: '映画の結末', content: '<p>犯人は店主だった https://news.example/spoiler</p>')
      create(:media_attachment, actor: owner, object: post, remote_url: 'https://media.example/ending.jpg')

      data = post_page_data(post)

      expect(data).to include('@type' => 'SocialMediaPosting', 'url' => "#{base_url}/@owner/#{post.id}")
      expect(data.keys).not_to include('text', 'image', 'sharedContent')
      expect(data.to_json).not_to include('犯人', 'ending.jpg', 'spoiler')
    end

    it 'does not carry the attachments of a sensitive post' do
      post = own_post(sensitive: true, content: '<p>本文は出す</p>')
      create(:media_attachment, actor: owner, object: post, remote_url: 'https://media.example/hidden.jpg')

      data = post_page_data(post)

      expect(data['text']).to eq('<p>本文は出す</p>')
      expect(data.keys).not_to include('image')
    end

    it 'puts no structured data on a followers-only or direct post, even for the owner' do
      posts = %w[private direct].map { |visibility| own_post(visibility: visibility, content: '<p>内緒の本文</p>') }
      post '/login', params: { username: owner.username, password: 'correct-horse-battery' }

      posts.each do |post|
        get post_html_path(owner.username, post.id)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include('内緒の本文')
        expect(structured_data_scripts).to be_empty
      end
    end
  end
end
