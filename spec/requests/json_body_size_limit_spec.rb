# frozen_string_literal: true

require 'rails_helper'

# 大きすぎるJSONの本文は、どのURLあてでも、Railsが読んで解析する前に断る
RSpec.describe 'Oversized JSON request bodies' do # rubocop:disable RSpec/DescribeClass
  let(:huge_json) { "[#{'0,' * (1024 * 1024)}0]" }

  it 'answers 413 without parsing the body, even for a path that does not exist' do
    allow(ActiveSupport::JSON).to receive(:decode).and_call_original

    post '/no-such-path', params: huge_json, headers: { 'CONTENT_TYPE' => 'application/json' }

    expect(response).to have_http_status(:content_too_large)
    expect(ActiveSupport::JSON).not_to have_received(:decode)
  end

  it 'answers 413 without parsing the body when the Content-Type has something after a comma' do
    allow(ActiveSupport::JSON).to receive(:decode).and_call_original

    ['application/json, text/plain', 'application/json,'].each do |content_type|
      post '/no-such-path', params: huge_json, headers: { 'CONTENT_TYPE' => content_type }

      expect(response).to have_http_status(:content_too_large), content_type
    end
    expect(ActiveSupport::JSON).not_to have_received(:decode)
  end

  it 'answers 413 for an oversized activity sent to the inbox' do
    post '/inbox', params: huge_json, headers: { 'CONTENT_TYPE' => 'application/activity+json' }

    expect(response).to have_http_status(:content_too_large)
  end

  it 'still serves ordinary JSON requests' do
    post '/no-such-path', params: '{"a":1}', headers: { 'CONTENT_TYPE' => 'application/json' }

    expect(response).not_to have_http_status(:content_too_large)
  end
end
