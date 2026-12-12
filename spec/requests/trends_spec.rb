# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Trending tags', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  def tag_post(tag, actor: create(:actor, :remote), at: Time.current, visibility: 'public')
    travel_to(at) do
      create(:object_tag, tag: tag, object: create(:activity_pub_object, :remote, actor: actor, visibility: visibility))
    end
  end

  def trending_names
    get '/api/v1/trends', params: { limit: 10 }, headers: auth
    response.parsed_body.pluck('name')
  end

  it 'ranks tags by how many accounts on other servers used them this week' do
    many = create(:tag, name: 'many')
    few = create(:tag, name: 'few')
    3.times { tag_post(many) }
    bot = create(:actor, :remote)
    5.times { tag_post(few, actor: bot) }

    expect(trending_names).to eq(%w[many few])
  end

  it 'leaves out tags used only before this week' do
    tag_post(create(:tag, name: 'old'), at: 8.days.ago)
    tag_post(create(:tag, name: 'new'))

    expect(trending_names).to eq(%w[new])
  end

  # Mastodonと同じく、公開の投稿だけで数える(未収載・フォロワー限定・DMのタグは話題に出さない)
  it 'leaves out tags used only in posts that are not public' do
    tag_post(create(:tag, name: 'open'))
    %w[unlisted private direct].each do |visibility|
      tag = create(:tag, name: "hidden#{visibility}")
      3.times { tag_post(tag, visibility: visibility) }
    end

    expect(trending_names).to eq(%w[open])
  end

  it 'leaves out tags used only on this server' do
    local = create(:tag, name: 'mine')
    create(:object_tag, tag: local, object: create(:activity_pub_object, actor: user))

    expect(trending_names).to be_empty
  end

  # 集計は数秒かかるので、毎時のジョブが済ませておき、要求の中では流さない
  context 'with a cache', :memory_cache do
    def object_tag_queries(&)
      statements = []
      counter = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?('object_tags') }
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
      statements
    end

    before do
      many = create(:tag, name: 'many')
      3.times { tag_post(many) }
      tag_post(create(:tag, name: 'few'))
    end

    it 'answers from the hourly count without counting in the request, even when one run was missed' do
      RefreshTrendingTagsJob.perform_now
      travel 2.hours

      names = nil
      expect(object_tag_queries { names = trending_names }).to be_empty
      expect(names).to eq(%w[many few])
    end

    it 'counts in the request when the hourly count has not run yet' do
      names = nil
      expect(object_tag_queries { names = trending_names }).not_to be_empty
      expect(names).to eq(%w[many few])
    end
  end
end
