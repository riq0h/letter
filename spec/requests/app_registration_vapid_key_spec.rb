# frozen_string_literal: true

require 'rails_helper'

# VAPIDの公開鍵が読めない形で設定されていても、アプリの登録は通す
RSpec.describe 'App registration with an unreadable VAPID key', type: :request do
  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return('not-a-pem-key')
  end

  it 'registers the app without a VAPID key' do
    post '/api/v1/apps', params: { client_name: 'Client', redirect_uris: 'urn:ietf:wg:oauth:2.0:oob', scopes: 'read' }

    expect(response).to have_http_status(:success)
    expect(response.parsed_body['client_id']).to be_present
    expect(response.parsed_body['vapid_key']).to be_nil
  end
end
