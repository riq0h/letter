# frozen_string_literal: true

require 'rails_helper'

# クライアントに名乗る版。クライアントは version と api_versions で機能を出し分けるので、Mastodon 5.0 と同じ形で
# 名乗り、名乗った版にある機能のうち letter に無いものは、設定していない Mastodon と同じ答えにする
RSpec.describe 'Instance version', type: :request do
  # Phanpy が版を比べるのに使う compare-versions(6.1)の semver の読み方。合わない文字列は比べるときに例外になり、
  # 版で出し分ける機能がすべて無効になる
  let(:compare_versions_semver) do
    /\A[v^~<>=]*?(\d+)
      (?:\.([x*]|\d+)(?:\.([x*]|\d+)(?:\.([x*]|\d+))?
      (?:-([\da-z-]+(?:\.[\da-z-]+)*))?(?:\+[\da-z-]+(?:\.[\da-z-]+)*)?)?)?\z/ix
  end

  it 'names Mastodon 5.0.0 with letter as build metadata, in a form semver readers accept' do
    %w[v1 v2].each do |api|
      get "/api/#{api}/instance"

      version = response.parsed_body['version']
      expect(version).to eq('5.0.0+letter.1.0')
      expect(version.match(compare_versions_semver)&.captures&.first(3)).to eq(%w[5 0 0])
    end
  end

  it 'reports API version 12 in v2 only, as Mastodon 5.0 does' do
    get '/api/v2/instance'
    expect(response.parsed_body['api_versions']).to eq('mastodon' => 12)

    get '/api/v1/instance'
    expect(response.parsed_body).not_to have_key('api_versions')
  end

  it 'answers like a Mastodon without translation or a #Wrapstodon campaign' do
    get '/api/v2/instance'

    expect(response.parsed_body.dig('configuration', 'translation')).to eq('enabled' => false)
    expect(response.parsed_body).to have_key('wrapstodon')
    expect(response.parsed_body['wrapstodon']).to be_nil

    get '/api/v1/instance/translation_languages'

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
  end

  describe '/api/v1/annual_reports' do
    let(:user) { create(:actor, username: 'owner', local: true) }
    let(:auth) { bearer_headers_for(user) }
    let(:year) { Time.current.year }

    it 'has no reports, and the user is not eligible for one' do
      get '/api/v1/annual_reports', headers: auth
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq('annual_reports' => [], 'accounts' => [], 'statuses' => [])

      get "/api/v1/annual_reports/#{year}/state", headers: auth
      expect(response.parsed_body).to eq('state' => 'ineligible')

      get "/api/v1/annual_reports/#{year}", headers: auth
      expect(response).to have_http_status(:not_found)

      post "/api/v1/annual_reports/#{year}/read", headers: auth
      expect(response).to have_http_status(:not_found)
    end

    it 'does not start making a report' do
      post "/api/v1/annual_reports/#{year}/generate", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({})
    end
  end
end
