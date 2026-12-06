# frozen_string_literal: true

require 'rails_helper'

# 公開のWebページの投稿カード。動画は再生するまで読み込まず(サムネイルがあれば見せる)、音声は再生プレイヤーで
# 出す(Mastodonと同じ)。投稿や添付、返信が増えても、ページを作る問い合わせの数は増えない
RSpec.describe 'Media and queries on the public pages', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }

  # 添付の種類(:image・:video・:audio)を並べて、その添付の付いた投稿を作る
  def post_with(*media_types, actor: owner, **attrs)
    status = create(:activity_pub_object, :note, actor: actor, **attrs)
    media_types.each { |type| create(:media_attachment, *([type] - [:image]), actor: actor, object: status) }
    status
  end

  def attach_thumbnail(media)
    media.thumbnail.attach(io: StringIO.new('thumbnail'), filename: 'thumb.jpg', content_type: 'image/jpeg')
  end

  def queries_for(path)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { get path }
    expect(response).to have_http_status(:ok)
    count
  end

  def expect_same_queries(path, add:)
    queries_for(path)
    before = queries_for(path)
    add.call

    expect(queries_for(path)).to eq(before)
  end

  describe 'videos and audio' do
    let!(:status) { post_with(:video, :audio) }
    let(:video) { status.media_attachments.find(&:video?) }
    let(:audio) { status.media_attachments.find(&:audio?) }

    before { attach_thumbnail(video) }

    it 'does not load the videos of the top page before they are played, and shows their thumbnails' do
      get root_path

      expect(response.body).not_to include('preload="auto"')
      expect(response.body).to match(/<video[^>]*preload="none"[^>]*poster="[^"]*thumb\.jpg"/)
      expect(response.body).to match(/<audio[^>]*controls[^>]*src="https:\/\/example\.com\/audio\.mp3"/)
    end

    it 'reads only the metadata of the video on the page of the post' do
      get post_html_path(owner.username, status.id)

      expect(response.body).to match(/<video[^>]*preload="metadata"[^>]*poster="[^"]*thumb\.jpg"/)
      expect(response.body).to match(/<audio[^>]*controls/)
    end

    it 'shows no thumbnail for a video that has none' do
      video.thumbnail.purge

      get profile_path(owner.username)

      expect(response.body).to match(/<video[^>]*preload="none"/)
      expect(response.body).not_to include('poster=')
    end
  end

  describe 'query count' do
    it 'reads the top page with the same number of queries however many posts with media there are' do
      2.times { post_with(:image, :video) }

      expect_same_queries(root_path, add: -> { 3.times { post_with(:image, :video) } })
    end

    it 'reads the profile page with the same number of queries however many posts with media there are' do
      2.times { post_with(:image, :video) }

      expect_same_queries(profile_path(owner.username), add: -> { 3.times { post_with(:image, :video) } })
    end

    it 'reads the tag page with the same number of queries however many posts with media there are' do
      tag = create(:tag, name: 'photo')
      tagged = -> { create(:object_tag, tag: tag, object: post_with(:image, visibility: 'public')) }
      2.times { tagged.call }

      expect_same_queries('/tags/photo', add: -> { 3.times { tagged.call } })
    end

    it 'reads the replies on the page of a post with the same number of queries however many there are' do
      status = post_with(:image)
      reply = ->(actor) { post_with(:image, actor: actor, in_reply_to_ap_id: status.ap_id) }
      2.times { reply.call(create(:actor, local: true)) }

      expect_same_queries(post_html_path(owner.username, status.id), add: -> { 3.times { reply.call(create(:actor, local: true)) } })
      expect(response.body.scan('post-reply-content').size).to eq(5)
    end
  end
end
