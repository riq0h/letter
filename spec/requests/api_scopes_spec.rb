# frozen_string_literal: true

require 'rails_helper'

# APIの各エンドポイントが求めるスコープの表。並びはMastodonの対応するコントローラと同じで、
# 書かれたスコープのどれか1つを持つトークンだけが通る
module ApiScopesTable # rubocop:disable Metrics/ModuleLength
  r_accounts = %w[read read:accounts]
  r_statuses = %w[read read:statuses]
  r_lists = %w[read read:lists]
  r_notifications = %w[read read:notifications]
  r_filters = %w[read read:filters]
  r_follows = %w[follow read read:follows]
  r_blocks = %w[follow read read:blocks]
  w_accounts = %w[write write:accounts]
  w_statuses = %w[write write:statuses]
  w_lists = %w[write write:lists]
  w_notifications = %w[write write:notifications]
  w_filters = %w[write write:filters]
  w_media = %w[write write:media]
  w_follows = %w[follow write write:follows]
  w_blocks = %w[follow write write:blocks]
  w_mutes = %w[follow write write:mutes]
  push = %w[push]
  admin_r_accounts = %w[admin:read admin:read:accounts]
  admin_w_accounts = %w[admin:write admin:write:accounts]
  admin_r_reports = %w[admin:read admin:read:reports]
  admin_w_reports = %w[admin:write admin:write:reports]

  # トークンが必須のエンドポイント
  REQUIRED = {
    'GET /api/v1/accounts/verify_credentials' => %w[profile read read:accounts],
    'PATCH /api/v1/accounts/update_credentials' => w_accounts,
    'GET /api/v1/profile' => %w[profile read read:accounts],
    'PATCH /api/v1/profile' => w_accounts,
    'PUT /api/v1/profile' => w_accounts,
    'DELETE /api/v1/profile/avatar' => w_accounts,
    'DELETE /api/v1/profile/header' => w_accounts,
    'GET /api/v1/accounts/relationships' => %w[read read:follows],
    'GET /api/v1/accounts/search' => r_accounts,
    'POST /api/v1/accounts/:id/follow' => w_follows,
    'POST /api/v1/accounts/:id/unfollow' => w_follows,
    'POST /api/v1/accounts/:id/block' => w_blocks,
    'POST /api/v1/accounts/:id/unblock' => w_blocks,
    'POST /api/v1/accounts/:id/mute' => w_mutes,
    'POST /api/v1/accounts/:id/unmute' => w_mutes,
    'POST /api/v1/accounts/:id/note' => w_accounts,
    'POST /api/v1/accounts/:id/remove_from_followers' => w_follows,
    'GET /api/v1/accounts/:id/lists' => r_lists,
    'POST /api/v1/accounts/:id/pin' => w_accounts,
    'POST /api/v1/accounts/:id/unpin' => w_accounts,
    'POST /api/v1/accounts/:id/endorse' => w_accounts,
    'POST /api/v1/accounts/:id/unendorse' => w_accounts,
    'GET /api/v1/accounts/familiar_followers' => %w[read read:follows],
    'GET /api/v1/endorsements' => r_accounts,
    'GET /api/v1/accounts/:account_id/in_collections' => %w[read read:collections],
    'POST /api/v1/collections' => %w[write write:collections],
    'PATCH /api/v1/collections/:id' => %w[write write:collections],
    'PUT /api/v1/collections/:id' => %w[write write:collections],
    'DELETE /api/v1/collections/:id' => %w[write write:collections],
    'POST /api/v1/collections/:collection_id/items' => %w[write write:collections],
    'DELETE /api/v1/collections/:collection_id/items/:id' => %w[write write:collections],
    'POST /api/v1/collections/:collection_id/items/:id/revoke' => %w[write write:collections],

    'POST /api/v1/statuses' => w_statuses,
    'PATCH /api/v1/statuses/:id' => w_statuses,
    'PUT /api/v1/statuses/:id' => w_statuses,
    'DELETE /api/v1/statuses/:id' => w_statuses,
    'GET /api/v1/statuses/:id/source' => r_statuses,
    'GET /api/v1/statuses/:id/quoted_by' => r_statuses,
    'GET /api/v1/statuses/:id/quotes' => r_statuses,
    'POST /api/v1/statuses/:id/favourite' => %w[write write:favourites],
    'POST /api/v1/statuses/:id/unfavourite' => %w[write write:favourites],
    'POST /api/v1/statuses/:id/reblog' => w_statuses,
    'POST /api/v1/statuses/:id/unreblog' => w_statuses,
    'POST /api/v1/statuses/:id/quote' => w_statuses,
    'POST /api/v1/statuses/:id/quotes/:quoting_status_id/revoke' => w_statuses,
    'PUT /api/v1/statuses/:id/interaction_policy' => w_statuses,
    'POST /api/v1/statuses/:id/pin' => w_accounts,
    'POST /api/v1/statuses/:id/unpin' => w_accounts,
    'POST /api/v1/statuses/:id/bookmark' => %w[write write:bookmarks],
    'POST /api/v1/statuses/:id/unbookmark' => %w[write write:bookmarks],
    'POST /api/v1/statuses/:id/mute' => %w[write write:mutes],
    'POST /api/v1/statuses/:id/unmute' => %w[write write:mutes],

    'POST /api/v1/tags/:id/follow' => w_follows,
    'POST /api/v1/tags/:id/unfollow' => w_follows,
    'GET /api/v1/followed_tags' => r_follows,
    'GET /api/v1/featured_tags' => r_accounts,
    'GET /api/v1/featured_tags/suggestions' => r_accounts,
    'POST /api/v1/featured_tags' => w_accounts,
    'DELETE /api/v1/featured_tags/:id' => w_accounts,

    'GET /api/v1/timelines/home' => r_statuses,
    'GET /api/v1/timelines/list/:id' => r_lists,

    'GET /api/v1/mutes' => %w[follow read read:mutes],
    'GET /api/v1/blocks' => r_blocks,
    'GET /api/v1/domain_blocks' => r_blocks,
    'POST /api/v1/domain_blocks' => w_blocks,
    'DELETE /api/v1/domain_blocks' => w_blocks,
    'GET /api/v1/domain_blocks/preview' => w_blocks,
    'GET /api/v1/follow_requests' => r_follows,
    'POST /api/v1/follow_requests/:id/authorize' => w_follows,
    'POST /api/v1/follow_requests/:id/reject' => w_follows,

    'POST /api/v1/media' => w_media,
    'GET /api/v1/media/:id' => w_media,
    'PATCH /api/v1/media/:id' => w_media,
    'PUT /api/v1/media/:id' => w_media,
    'DELETE /api/v1/media/:id' => w_media,
    'POST /api/v2/media' => w_media,

    'GET /api/v1/conversations' => r_statuses,
    'GET /api/v1/conversations/:id' => r_statuses,
    'DELETE /api/v1/conversations/:id' => %w[write write:conversations],
    'POST /api/v1/conversations/:id/read' => %w[write write:conversations],
    'POST /api/v1/conversations/:id/unread' => %w[write write:conversations],

    'GET /api/v1/notifications' => r_notifications,
    'GET /api/v1/notifications/:id' => r_notifications,
    'GET /api/v1/notifications/unread_count' => r_notifications,
    'GET /api/v1/notifications/policy' => r_notifications,
    'PUT /api/v1/notifications/policy' => w_notifications,
    'PATCH /api/v1/notifications/policy' => w_notifications,
    'GET /api/v1/notifications/requests' => r_notifications,
    'GET /api/v1/notifications/requests/:id' => r_notifications,
    'GET /api/v1/notifications/requests/merged' => r_notifications,
    'POST /api/v1/notifications/requests/accept' => w_notifications,
    'POST /api/v1/notifications/requests/dismiss' => w_notifications,
    'POST /api/v1/notifications/requests/:id/accept' => w_notifications,
    'POST /api/v1/notifications/requests/:id/dismiss' => w_notifications,
    'POST /api/v1/notifications/clear' => w_notifications,
    'POST /api/v1/notifications/:id/dismiss' => w_notifications,
    'GET /api/v2/notifications' => r_notifications,
    'GET /api/v2/notifications/unread_count' => r_notifications,
    'GET /api/v2/notifications/policy' => r_notifications,
    'PUT /api/v2/notifications/policy' => w_notifications,
    'PATCH /api/v2/notifications/policy' => w_notifications,
    'GET /api/v2/notifications/:group_key' => r_notifications,
    'GET /api/v2/notifications/:group_key/accounts' => r_notifications,
    'POST /api/v2/notifications/clear' => w_notifications,
    'POST /api/v2/notifications/:group_key/dismiss' => w_notifications,

    'GET /api/v1/bookmarks' => %w[read read:bookmarks],
    'GET /api/v1/favourites' => %w[read read:favourites],
    'GET /api/v1/markers' => r_statuses,
    'POST /api/v1/markers' => w_statuses,

    'GET /api/v1/lists' => r_lists,
    'GET /api/v1/lists/:id' => r_lists,
    'GET /api/v1/lists/:id/accounts' => r_lists,
    'POST /api/v1/lists' => w_lists,
    'PUT /api/v1/lists/:id' => w_lists,
    'DELETE /api/v1/lists/:id' => w_lists,
    'POST /api/v1/lists/:id/accounts' => w_lists,
    'DELETE /api/v1/lists/:id/accounts' => w_lists,

    'GET /api/v1/polls/:id' => r_statuses,
    'POST /api/v1/polls/:id/votes' => w_statuses,
    'GET /api/v1/scheduled_statuses' => r_statuses,
    'GET /api/v1/scheduled_statuses/:id' => r_statuses,
    'PATCH /api/v1/scheduled_statuses/:id' => w_statuses,
    'PUT /api/v1/scheduled_statuses/:id' => w_statuses,
    'DELETE /api/v1/scheduled_statuses/:id' => w_statuses,

    'POST /api/v1/reports' => %w[write write:reports],
    'GET /api/v1/suggestions' => r_accounts,
    'DELETE /api/v1/suggestions/:id' => w_accounts,
    'GET /api/v1/preferences' => r_accounts,
    'GET /api/v1/annual_reports' => r_accounts,
    'GET /api/v1/annual_reports/:id' => r_accounts,
    'GET /api/v1/annual_reports/:id/state' => r_accounts,
    'POST /api/v1/annual_reports/:id/read' => w_accounts,
    'POST /api/v1/annual_reports/:id/generate' => w_accounts,
    'POST /api/v1/announcements/:id/dismiss' => w_accounts,
    'PUT /api/v1/announcements/:announcement_id/reactions/:id' => %w[write write:favourites],
    'DELETE /api/v1/announcements/:announcement_id/reactions/:id' => %w[write write:favourites],
    'GET /api/v2/search' => %w[read read:search],

    'GET /api/v1/filters' => r_filters,
    'GET /api/v1/filters/:id' => r_filters,
    'POST /api/v1/filters' => w_filters,
    'PATCH /api/v1/filters/:id' => w_filters,
    'PUT /api/v1/filters/:id' => w_filters,
    'DELETE /api/v1/filters/:id' => w_filters,
    'GET /api/v2/filters' => r_filters,
    'GET /api/v2/filters/:id' => r_filters,
    'POST /api/v2/filters' => w_filters,
    'PATCH /api/v2/filters/:id' => w_filters,
    'PUT /api/v2/filters/:id' => w_filters,
    'DELETE /api/v2/filters/:id' => w_filters,
    'GET /api/v2/filters/:filter_id/keywords' => r_filters,
    'POST /api/v2/filters/:filter_id/keywords' => w_filters,
    'GET /api/v2/filters/keywords/:id' => r_filters,
    'PATCH /api/v2/filters/keywords/:id' => w_filters,
    'PUT /api/v2/filters/keywords/:id' => w_filters,
    'DELETE /api/v2/filters/keywords/:id' => w_filters,
    'GET /api/v2/filters/:filter_id/statuses' => r_filters,
    'POST /api/v2/filters/:filter_id/statuses' => w_filters,
    'GET /api/v2/filters/statuses/:id' => r_filters,
    'DELETE /api/v2/filters/statuses/:id' => w_filters,

    'GET /api/v1/push/subscription' => push,
    'POST /api/v1/push/subscription' => push,
    'PUT /api/v1/push/subscription' => push,
    'DELETE /api/v1/push/subscription' => push,

    'GET /api/v1/admin/dashboard' => %w[admin:read],
    'GET /api/v1/admin/accounts' => admin_r_accounts,
    'GET /api/v1/admin/accounts/:id' => admin_r_accounts,
    'DELETE /api/v1/admin/accounts/:id' => admin_w_accounts,
    'POST /api/v1/admin/accounts/:id/enable' => admin_w_accounts,
    'POST /api/v1/admin/accounts/:id/suspend' => admin_w_accounts,
    'GET /api/v1/admin/reports' => admin_r_reports,
    'GET /api/v1/admin/reports/:id' => admin_r_reports,
    'POST /api/v1/admin/reports/:id/assign_to_self' => admin_w_reports,
    'POST /api/v1/admin/reports/:id/unassign' => admin_w_reports,
    'POST /api/v1/admin/reports/:id/resolve' => admin_w_reports,
    'POST /api/v1/admin/reports/:id/reopen' => admin_w_reports
  }.freeze

  # トークンなしでも見られるが、トークンを付けたらスコープを確かめるエンドポイント
  OPTIONAL = {
    'GET /api/v1/accounts' => r_accounts,
    'GET /api/v1/accounts/lookup' => r_accounts,
    'GET /api/v1/accounts/:id' => r_accounts,
    'GET /api/v1/accounts/:id/statuses' => r_statuses,
    'GET /api/v1/accounts/:id/followers' => r_accounts,
    'GET /api/v1/accounts/:id/following' => r_accounts,
    'GET /api/v1/accounts/:id/endorsements' => r_accounts,
    'GET /api/v1/accounts/:account_id/collections' => %w[read read:collections],
    'GET /api/v1/collections/:id' => %w[read read:collections],
    'GET /api/v1/statuses' => r_statuses,
    'GET /api/v1/statuses/:id' => r_statuses,
    'GET /api/v1/statuses/:id/context' => r_statuses,
    'GET /api/v1/statuses/:id/history' => r_statuses,
    'GET /api/v1/statuses/:id/reblogged_by' => r_accounts,
    'GET /api/v1/statuses/:id/favourited_by' => r_accounts,
    'GET /api/v1/timelines/public' => r_statuses,
    'GET /api/v1/timelines/tag/:hashtag' => r_statuses
  }.freeze

  # トークンがあればスコープを問わないエンドポイント
  ANY_TOKEN = [
    'GET /api/v1/apps/verify_credentials',
    'GET /api/v1/announcements',
    'GET /api/v1/trends',
    'GET /api/v1/trends/tags',
    'GET /api/v1/trends/statuses',
    'GET /api/v1/trends/links'
  ].freeze

  # トークンを見ないエンドポイント
  OPEN_TO_ALL = [
    'POST /api/v1/apps',
    'GET /api/v1/accounts/:id/featured_tags',
    'GET /api/v1/tags/:id',
    'GET /api/v1/instance',
    'GET /api/v1/instance/activity',
    'GET /api/v1/instance/rules',
    'GET /api/v1/instance/extended_description',
    'GET /api/v1/instance/translation_languages',
    'GET /api/v1/custom_emojis',
    'GET /api/v2/instance',
    'GET /api/v2/suggestions'
  ].freeze

  ALL_SCOPES = %w[profile read write follow push admin:read admin:write].freeze
  USUAL_CLIENT_SCOPES = 'read write follow push'
end

RSpec.describe 'API scopes' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:other) { create(:actor, username: 'other', local: true) }
  let(:status) { create(:activity_pub_object, actor: owner, local: true, visibility: 'public') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end

  def auth(scopes)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: scopes,
                                            expires_in: 2.hours)
    { 'Authorization' => "Bearer #{token.token}" }
  end

  def call(endpoint, headers = {})
    verb, pattern = endpoint.split
    # 管理APIと、その他の :id などは、存在しないIDにする(スコープの確認は対象を探す前に行われる)
    path = pattern.sub('/api/v1/accounts/:id', "/api/v1/accounts/#{other.id}")
                  .sub('/api/v1/statuses/:id', "/api/v1/statuses/#{status.id}")
    path = path.gsub(/:\w+/, '0')
    path += '?acct=other' if pattern.end_with?('/lookup')
    process(verb.downcase.to_sym, path, headers: headers)
    response.status
  end

  ApiScopesTable::REQUIRED.each do |endpoint, scopes|
    admin = scopes.first.start_with?('admin:')

    it "#{endpoint} needs one of #{scopes.join(', ')}" do
      aggregate_failures do
        expect(call(endpoint)).to eq(401)
        expect(call(endpoint, auth((ApiScopesTable::ALL_SCOPES - scopes).join(' ')))).to eq(403)
        scopes.each { |scope| expect(call(endpoint, auth(scope))).not_to be_in([401, 403]), scope }
      end
    end

    if admin
      it "#{endpoint} refuses the scopes a usual client asks for" do
        expect(call(endpoint, auth(ApiScopesTable::USUAL_CLIENT_SCOPES))).to eq(403)
      end
    else
      it "#{endpoint} accepts the scopes a usual client asks for" do
        expect(call(endpoint, auth(ApiScopesTable::USUAL_CLIENT_SCOPES))).not_to be_in([401, 403])
      end
    end
  end

  ApiScopesTable::OPTIONAL.each do |endpoint, scopes|
    it "#{endpoint} is open without a token and needs one of #{scopes.join(', ')} with a token" do
      aggregate_failures do
        expect(call(endpoint)).not_to be_in([401, 403])
        expect(call(endpoint, auth((ApiScopesTable::ALL_SCOPES - scopes).join(' ')))).to eq(403)
        scopes.each { |scope| expect(call(endpoint, auth(scope))).not_to be_in([401, 403]), scope }
        expect(call(endpoint, auth(ApiScopesTable::USUAL_CLIENT_SCOPES))).not_to be_in([401, 403])
      end
    end
  end

  ApiScopesTable::ANY_TOKEN.each do |endpoint|
    it "#{endpoint} accepts a token of any scope" do
      aggregate_failures do
        expect(call(endpoint)).to eq(401)
        expect(call(endpoint, auth('push'))).not_to be_in([401, 403])
      end
    end
  end

  it 'refuses every write with a read-only token' do
    writes = ApiScopesTable::REQUIRED.keys.reject { |endpoint| endpoint.start_with?('GET') }

    aggregate_failures do
      writes.each { |endpoint| expect(call(endpoint, auth('read'))).to eq(403), endpoint }
    end
  end

  it 'lists every API route in the tables above' do
    routes = Rails.application.routes.routes.filter_map do |route|
      path = route.path.spec.to_s.delete_suffix('(.:format)')
      next unless path.start_with?('/api/v1/', '/api/v2/') && route.defaults[:controller]
      next if route.defaults[:action].in?(%w[new edit])

      "#{route.verb} #{path}"
    end

    listed = ApiScopesTable::REQUIRED.keys + ApiScopesTable::OPTIONAL.keys + ApiScopesTable::ANY_TOKEN + ApiScopesTable::OPEN_TO_ALL
    expect(routes - listed).to be_empty
  end
end
