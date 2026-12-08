# frozen_string_literal: true

require 'rails_helper'

# 注目のハッシュタグを他サーバへ見せる(MastodonのアクターのfeaturedTagsと、/users/:username/collections/tags)。
# 足した・外したときはプロフィールの更新(Update)を送る。Mastodonは受けるたびに featuredTags を取り直す
RSpec.describe 'Featured tags for other servers', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, username: 'hana') }
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }

  before do
    # まだ送っていないことの印を覚えておけるよう、値を保存するキャッシュにする
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) do |**args|
      sent << args[:activity]
      { success: true, code: 202 }
    end
  end

  # activity+json の応答は parsed_body では読まれないので、明示的に読む
  def json_body
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  def feature(name)
    user.featured_tags.create!(tag: Tag.find_or_create_by_display_name(name))
  end

  it 'lists them as Hashtags in an unordered collection' do
    feature('Tea')

    get "/users/#{user.username}/collections/tags", headers: { 'Accept' => 'application/activity+json' }

    expect(response).to have_http_status(:ok)
    expect(json_body).to include('id' => "#{base_url}/users/hana/collections/tags", 'type' => 'Collection', 'totalItems' => 1,
                                 'items' => [{ 'type' => 'Hashtag', 'href' => "#{base_url}/tags/tea", 'name' => '#Tea' }])
  end

  it 'points to the collection from the actor document' do
    get "/users/#{user.username}", headers: { 'Accept' => 'application/activity+json' }

    expect(json_body['featuredTags']).to eq("#{base_url}/users/hana/collections/tags")
    expect(json_body['@context'].grep(Hash).reduce({}, :merge)['featuredTags'])
      .to eq('@id' => 'toot:featuredTags', '@type' => '@id')
  end

  describe 'adding and removing one from a client' do
    let(:auth) { bearer_headers_for(user, scopes: 'read write') }
    let(:follower) do
      create(:actor, :remote, domain: 'friends.example', ap_id: 'https://friends.example/users/sora',
                              inbox_url: 'https://friends.example/users/sora/inbox')
    end

    before { create(:follow, actor: follower, target_actor: user, accepted: true) }

    it 'sends the profile to the followers, pointing to the collection' do
      perform_enqueued_jobs(only: SendProfileUpdateJob) { post '/api/v1/featured_tags', params: { name: 'Tea' }, headers: auth }

      expect(response).to have_http_status(:ok)
      update = sent.find { |activity| activity['type'] == 'Update' }
      expect(update['object']).to include('id' => user.ap_id, 'featuredTags' => "#{base_url}/users/hana/collections/tags")
    end

    it 'sends the profile again when one is removed' do
      featured = feature('Tea')
      perform_enqueued_jobs(only: SendProfileUpdateJob)
      sent.clear

      perform_enqueued_jobs(only: SendProfileUpdateJob) { delete "/api/v1/featured_tags/#{featured.id}", headers: auth }

      expect(response).to have_http_status(:ok)
      expect(sent.pluck('type')).to include('Update')
    end
  end
end
