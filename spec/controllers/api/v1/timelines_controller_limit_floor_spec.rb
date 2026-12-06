# frozen_string_literal: true

require 'rails_helper'

# タイムラインlimit下限フロア: Moshidon等はlimit=20固定で送るため、
# 設定(timeline_limit_floor)で1回の読み込み件数をサーバ側から引き上げる
RSpec.describe Api::V1::TimelinesController, type: :controller do
  let(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end

  def create_posts(count)
    create_list(:activity_pub_object, count, :note, actor: user, visibility: 'public')
  end

  def returned_count
    expect(response).to have_http_status(:ok)
    response.parsed_body.size
  end

  context 'when authenticated' do
    before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

    it 'returns as many statuses as requested when the floor is unset (default 0)' do
      create_posts(24)

      get :home, params: { limit: '20' }

      expect(returned_count).to eq(20)
    end

    it 'returns as many statuses as the configured floor when the client asks for fewer' do
      InstanceConfig.set('timeline_limit_floor', '23')
      create_posts(24)

      get :home, params: { limit: '20' }

      expect(returned_count).to eq(23)
    end

    it 'keeps a requested limit that is above the floor' do
      InstanceConfig.set('timeline_limit_floor', '21')
      create_posts(24)

      get :home, params: { limit: '22' }

      expect(returned_count).to eq(22)
    end

    # 下限は、クライアントが指定できる上限(80件)を超えても効く
    it 'applies a floor above the largest limit a client can request' do
      InstanceConfig.set('timeline_limit_floor', '85')
      create_posts(86)

      get :home, params: { limit: '20' }

      expect(returned_count).to eq(85)
    end
  end

  context 'when anonymous (public timeline)' do
    it 'does not apply the floor to unauthenticated requests' do
      InstanceConfig.set('timeline_limit_floor', '23')
      create_posts(24)

      get :public, params: { limit: '20' }

      expect(returned_count).to eq(20)
    end
  end
end
