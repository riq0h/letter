# frozen_string_literal: true

require 'rails_helper'

# 設定画面(/config 以下)と管理用のAPIは、持ち主だけが使える
RSpec.describe 'Access to the settings and the admin API', type: :request do
  def self.config_routes
    Rails.application.routes.routes.select { |route| route.defaults[:controller] == 'config' }.map do |route|
      [route.verb.downcase.to_sym, route.path.spec.to_s.delete_suffix('(.:format)').gsub(':id', '1')]
    end
  end

  it 'covers the settings pages' do
    expect(self.class.config_routes).to include([:get, '/config'], [:patch, '/config'], [:post, '/config/relays'])
  end

  config_routes.each do |verb, path|
    it "sends a visitor who is not logged in to the login page on #{verb.upcase} #{path}" do
      public_send(verb, path)

      expect(response).to redirect_to('/login')
    end
  end

  it 'changes nothing when a visitor who is not logged in submits the settings' do
    owner = create(:actor, local: true, display_name: 'Owner')
    InstanceConfig.set('instance_name', 'Before')

    patch '/config', params: { config: { instance_name: 'After' }, actor: { display_name: 'Intruder' } }
    post '/config/relays', params: { relay: { inbox_url: 'https://relay.example/inbox' } }

    expect(InstanceConfig.find_by(config_key: 'instance_name').value).to eq('Before')
    expect(owner.reload.display_name).to eq('Owner')
    expect(Relay.count).to eq(0)
  end

  it 'shows the settings after logging in, and sends back to the login page after logging out' do
    owner = create(:actor, local: true, password: 'correct-horse-battery')

    post '/login', params: { username: owner.username, password: 'wrong-password' }
    get '/config'
    expect(response).to redirect_to('/login')

    post '/login', params: { username: owner.username, password: 'correct-horse-battery' }
    get '/config'
    expect(response).to have_http_status(:ok)

    delete '/logout'
    get '/config'
    expect(response).to redirect_to('/login')
  end

  describe 'the admin API' do
    let(:application) { Doorkeeper::Application.create!(name: 'Admin tool', redirect_uri: 'urn:ietf:wg:oauth:2.0:oob', scopes: 'admin:read') }

    def dashboard_as(actor)
      token = Doorkeeper::AccessToken.create!(application: application, resource_owner_id: actor.id, scopes: 'admin:read')
      get '/api/v1/admin/dashboard', headers: { 'Authorization' => "Bearer #{token.token}" }
    end

    it 'answers the admin' do
      dashboard_as(create(:actor, local: true))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('software' => 'letter')
    end

    it 'refuses an account that is not an admin, even with a token of the admin scope' do
      account = create(:actor, local: true)
      account.update!(admin: false)

      dashboard_as(account)

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).not_to have_key('stats')
    end

    it 'refuses a request without a token' do
      get '/api/v1/admin/dashboard'

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
