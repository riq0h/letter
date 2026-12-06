# frozen_string_literal: true

require 'rails_helper'

# 設定(名前・説明・連絡先・管理者)の未設定のときの値は、画面・API・NodeInfo・設定画面で同じものを使う
RSpec.describe 'Defaults of the instance settings', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }
  let(:description) { Rails.application.config.instance_description }

  def log_in
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  it 'describes the server the same way in the API, NodeInfo and the settings page' do
    get '/api/v1/instance'
    expect(response.parsed_body['description']).to eq(description)

    get '/nodeinfo/2.1'
    expect(response.parsed_body.dig('metadata', 'nodeDescription')).to eq(description)
    expect(response.parsed_body.dig('metadata', 'maintainer', 'name')).to eq(Rails.application.config.instance_maintainer)

    log_in
    get '/config'
    expect(response.parsed_body.at_css('textarea[name="config[instance_description]"]').text.strip).to eq(description)
  end

  it 'does not offer a placeholder address as the contact on the settings page' do
    log_in

    get '/config'

    expect(response.parsed_body.at_css('input[name="config[instance_contact_email]"]')['value'].to_s)
      .not_to include('localhost')
  end
end
