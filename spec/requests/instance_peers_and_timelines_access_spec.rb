# frozen_string_literal: true

require 'rails_helper'

# サーバの情報で、所有者の付き合いの範囲を外に出さないことと、タイムラインの読める範囲を正しく知らせること
RSpec.describe 'Instance information', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }

  def remote_account(domain)
    create(:actor, :remote, domain: domain, ap_id: "https://#{domain}/users/#{SecureRandom.hex(4)}")
  end

  it 'does not list the domains the server knows' do
    remote_account('friend.example')

    get '/api/v1/instance/peers'

    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include('friend.example')
  end

  # Mastodon の Instance.count と同じく、ブロックしたドメインも数える(一覧の peers は出さない)
  it 'counts the domains the owner blocked, as Mastodon does' do
    remote_account('friend.example')
    remote_account('spam.example')
    create(:domain_block, actor: owner, domain: 'spam.example')
    create(:actor, :remote, domain: 'hana.example', server_host: 'social.hana.example',
                            ap_id: 'https://social.hana.example/users/hana')
    create(:domain_block, actor: owner, domain: 'social.hana.example')

    get '/api/v1/instance'

    expect(response.parsed_body.dig('stats', 'domain_count')).to eq(3)
  end

  # 他サーバのアカウントが多いと、表の行を1つずつ読む数え方では数十秒かかり、その間ほかの要求も止まる。
  # ほかの表を引く条件を足しても落ちる。わざと足すとき(ブロックしたドメインを UNION で数えるなど)はこの期待も見直す
  it 'counts the domains from the index alone, without reading the rows of the accounts' do
    remote_account('friend.example')
    statements = []
    record = lambda do |*, payload|
      statements << [payload[:sql], payload[:binds]] if payload[:sql].include?('COUNT(DISTINCT "actors"."domain")')
    end

    ActiveSupport::Notifications.subscribed(record, 'sql.active_record') { get '/api/v1/instance' }

    expect(statements.size).to eq(1)
    sql, binds = statements.first
    plan = ActiveRecord::Base.connection.select_all("EXPLAIN QUERY PLAN #{sql}", 'EXPLAIN', binds).pluck('detail')
    expect(plan.grep(/actors/)).to contain_exactly(/\ASEARCH actors USING COVERING INDEX \S+ \(local=\?\)\z/)
    expect(plan.grep(/\A(?:SEARCH|SCAN)\b/)).to eq(plan.grep(/actors/))
  end

  it 'tells that the public and hashtag timelines can be read without a token, as they can' do
    get '/api/v2/instance'

    access = response.parsed_body.dig('configuration', 'timelines_access')
    expect(access.keys).to contain_exactly('live_feeds', 'hashtag_feeds', 'trending_link_feeds')
    expect(access.values).to all(eq('local' => 'public', 'remote' => 'public'))

    get '/api/v1/timelines/public'
    expect(response).to have_http_status(:ok)
    get '/api/v1/timelines/tag/garden'
    expect(response).to have_http_status(:ok)
  end
end
