# frozen_string_literal: true

require 'rails_helper'

# 公開タイムラインとタグのタイムラインの絞り込み。MastodonのPublicFeed・TagFeedと同じく、
# local・remote・only_mediaと、タグのタイムラインのany・all・noneを受け付ける
RSpec.describe 'Timeline filters', type: :request do
  let(:local_author) { create(:actor) }
  let(:remote_author) { create(:actor, :remote) }

  def local_post(*tags)
    tagged(create(:activity_pub_object, :note, actor: local_author), tags)
  end

  def remote_post(*tags)
    tagged(create(:activity_pub_object, :note, :remote, actor: remote_author), tags)
  end

  def tagged(status, names)
    names.each { |name| create(:object_tag, object: status, tag: Tag.find_by(name: name) || create(:tag, name: name)) }
    status
  end

  def with_media(status)
    create(:media_attachment, object: status, actor: status.actor)
    status
  end

  def timeline_ids(path, params = {})
    get path, params: params
    expect(response).to have_http_status(:ok)
    response.parsed_body.pluck('id')
  end

  describe 'GET /api/v1/timelines/public' do
    let!(:local_status) { local_post }
    let!(:remote_status) { remote_post }
    let!(:media_status) { with_media(remote_post) }

    it 'shows only the posts of other servers with remote' do
      expect(timeline_ids('/api/v1/timelines/public', remote: 'true')).to contain_exactly(remote_status.id.to_s, media_status.id.to_s)
    end

    it 'shows only the posts with media with only_media' do
      expect(timeline_ids('/api/v1/timelines/public', only_media: 'true')).to eq([media_status.id.to_s])
    end

    it 'reads local=0 as false' do
      expect(timeline_ids('/api/v1/timelines/public', local: '0')).to include(local_status.id.to_s, remote_status.id.to_s)
    end

    it 'does not narrow the posts when both local and remote are given' do
      expect(timeline_ids('/api/v1/timelines/public', local: 'true', remote: 'true'))
        .to include(local_status.id.to_s, remote_status.id.to_s)
    end

    it 'leaves out a post whose attachments were all removed by an edit' do
      media_status.update_column(:ordered_media_attachment_ids, [])

      expect(timeline_ids('/api/v1/timelines/public', only_media: 'true')).to be_empty
    end
  end

  describe 'GET /api/v1/timelines/tag/:hashtag' do
    let(:path) { '/api/v1/timelines/tag/Cats' }

    it 'narrows the posts with local, remote and only_media' do
      local_status = local_post('cats')
      remote_status = remote_post('cats')
      media_status = with_media(remote_post('cats'))

      expect(timeline_ids(path, local: 'true')).to eq([local_status.id.to_s])
      expect(timeline_ids(path, remote: 'true')).to eq([media_status.id.to_s, remote_status.id.to_s])
      expect(timeline_ids(path, only_media: 'true')).to eq([media_status.id.to_s])
    end

    it 'adds the posts with any of the tags in any, once each' do
      cats = local_post('cats')
      dogs = local_post('dogs')
      both = local_post('cats', 'dogs')
      local_post('birds')

      expect(timeline_ids(path, any: %w[dogs])).to eq([both.id.to_s, dogs.id.to_s, cats.id.to_s])
      expect(timeline_ids(path, any: 'dogs')).to eq([both.id.to_s, dogs.id.to_s, cats.id.to_s])
    end

    it 'keeps only the posts with all the tags in all' do
      local_post('cats')
      both = local_post('cats', 'dogs')

      expect(timeline_ids(path, all: %w[dogs])).to eq([both.id.to_s])
    end

    it 'leaves out the posts with any of the tags in none' do
      cats = local_post('cats')
      local_post('cats', 'dogs')

      expect(timeline_ids(path, none: %w[dogs Birds])).to eq([cats.id.to_s])
    end

    it 'finds the tags by the names clients send, including a tag made before the current naming rules' do
      legacy_status = local_post('legacy')
      Tag.find_by(name: 'legacy').update_column(:name, '旧規則。タグ')
      dogs = local_post('dogs')

      expect(timeline_ids("/api/v1/timelines/tag/#{ERB::Util.url_encode('旧規則。タグ')}", any: ['#Dogs']))
        .to eq([dogs.id.to_s, legacy_status.id.to_s])
    end

    it 'ignores the tags this server does not know, as Mastodon does' do
      cats = local_post('cats')

      expect(timeline_ids(path, all: %w[unknown], none: %w[unknown])).to eq([cats.id.to_s])
    end

    it 'uses up to TimelineQuery::TAG_LIMIT_PER_MODE tags of each mode, counting the tag of the timeline' do
      create(:tag, name: 'cats')
      names = Array.new(TimelineQuery::TAG_LIMIT_PER_MODE) { |index| "extra#{index}" }
      within_limit = local_post(names[-2])
      local_post(names[-1])

      expect(timeline_ids(path, any: names)).to eq([within_limit.id.to_s])
    end

    it 'keeps the page position with several tags in any' do
      older = local_post('dogs')
      newer = local_post('cats', 'dogs')

      expect(timeline_ids(path, any: %w[dogs], max_id: newer.id)).to eq([older.id.to_s])
    end
  end
end
