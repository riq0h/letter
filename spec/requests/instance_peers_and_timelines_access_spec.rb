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

  it 'does not count the domains the owner blocked' do
    remote_account('friend.example')
    remote_account('Spam.example')
    create(:domain_block, actor: owner, domain: 'spam.example')

    get '/api/v1/instance'

    expect(response.parsed_body.dig('stats', 'domain_count')).to eq(1)
  end

  it 'does not count the handle domain of an account whose server the owner blocked' do
    remote_account('friend.example')
    create(:actor, :remote, domain: 'hana.example', server_host: 'social.hana.example',
                            ap_id: 'https://social.hana.example/users/hana')
    create(:domain_block, actor: owner, domain: 'social.hana.example')

    get '/api/v1/instance'

    expect(response.parsed_body.dig('stats', 'domain_count')).to eq(1)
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
