# frozen_string_literal: true

require 'rails_helper'

# CSRFトークンは、Acceptヘッダに関係なく確かめる
RSpec.describe 'CSRF protection', type: :request do
  around do |example|
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  before { create(:actor, username: 'owner', local: true, password: 'correct horse battery') }

  let(:credentials) { { username: 'owner', password: 'correct horse battery' } }

  it 'asks for the token even when the request says it accepts ActivityPub' do
    post '/login', params: credentials, headers: { 'Accept' => 'application/activity+json' }

    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'logs in with the token from the form' do
    get '/login'
    token = Nokogiri::HTML5(response.body).at_css('input[name="authenticity_token"]')['value']

    post '/login', params: credentials.merge(authenticity_token: token)

    expect(response).to have_http_status(:found)
  end

  it 'does not save the settings submitted without the token, even from a logged-in browser' do
    get '/login'
    token = Nokogiri::HTML5(response.body).at_css('input[name="authenticity_token"]')['value']
    post '/login', params: credentials.merge(authenticity_token: token)
    InstanceConfig.set('instance_name', 'Before')

    patch '/config', params: { config: { instance_name: 'After' }, actor: { display_name: 'Changed' } }

    expect(response).to have_http_status(:unprocessable_content)
    expect(InstanceConfig.find_by(config_key: 'instance_name').value).to eq('Before')
    expect(Actor.find_by(username: 'owner').display_name).not_to eq('Changed')
  end

  it 'still accepts activities posted to the shared inbox without a token' do
    remote = create(:actor, :remote)
    allow(HttpSignatureVerifier).to receive(:new).and_return(instance_double(HttpSignatureVerifier, verify!: true))
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/1",
                 'type' => 'Like', 'actor' => remote.ap_id, 'object' => 'https://test.localhost/objects/none' }

    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post '/inbox', params: activity.to_json,
                   headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }

    expect(response).to have_http_status(:accepted)
  end
end
