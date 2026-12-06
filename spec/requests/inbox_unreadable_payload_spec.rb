# frozen_string_literal: true

require 'rails_helper'

# 個人のinboxに読めない本文が届いたら、相手が再送する500ではなく、共有のinboxと同じ422で断る
RSpec.describe 'Unreadable payloads sent to a personal inbox', type: :request do
  let(:recipient) { create(:actor, local: true) }
  let(:headers) { { 'Content-Type' => 'application/activity+json' } }

  def deliver(body)
    post "/users/#{recipient.username}/inbox", params: body, headers: headers
  end

  it 'rejects a body that is not JSON' do
    deliver('{"type": "Create", ')

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body['error']).to start_with('Invalid JSON')
  end

  it 'rejects an activity without a type and an actor' do
    deliver({ '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => 'https://remote.example/a/1' }.to_json)

    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'rejects an activity without @context' do
    deliver({ 'id' => 'https://remote.example/a/2', 'type' => 'Like',
              'actor' => 'https://remote.example/users/alice', 'object' => recipient.ap_id }.to_json)

    expect(response).to have_http_status(:unprocessable_content)
  end
end
