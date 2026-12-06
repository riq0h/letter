# frozen_string_literal: true

# APIのrequest specで使う、アプリのトークンのAuthorizationヘッダー
module ApiTokenHelpers
  def bearer_headers_for(actor, scopes: 'read write follow push')
    application = Doorkeeper::Application.create!(name: 'Test client', redirect_uri: 'https://app.example/callback',
                                                  confidential: false, scopes: scopes)
    token = Doorkeeper::AccessToken.create!(resource_owner_id: actor.id, application: application, scopes: scopes,
                                            expires_in: 2.hours)
    { 'Authorization' => "Bearer #{token.token}" }
  end
end

RSpec.configure do |config|
  config.include ApiTokenHelpers, type: :request
end
