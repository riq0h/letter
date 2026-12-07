# frozen_string_literal: true

require 'rails_helper'

# プロフィールの編集のAPI(Mastodon 4.6)。更新はPATCHでもPUTでも受け付ける(masto.jsを使うクライアントはPUTで送る)
RSpec.describe 'profile routes', type: :routing do
  it 'routes GET /api/v1/profile to the profile' do
    expect(get: '/api/v1/profile').to route_to('api/v1/profiles#show')
  end

  it 'routes PATCH and PUT /api/v1/profile to the update' do
    expect(patch: '/api/v1/profile').to route_to('api/v1/profiles#update')
    expect(put: '/api/v1/profile').to route_to('api/v1/profiles#update')
  end

  it 'routes DELETE of the avatar and the header' do
    expect(delete: '/api/v1/profile/avatar').to route_to('api/v1/profiles#destroy_avatar')
    expect(delete: '/api/v1/profile/header').to route_to('api/v1/profiles#destroy_header')
  end
end
