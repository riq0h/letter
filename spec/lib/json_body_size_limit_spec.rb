# frozen_string_literal: true

require 'rails_helper'

RSpec.describe JsonBodySizeLimit do
  let(:app) { ->(_env) { [200, {}, ['ok']] } }
  let(:middleware) { described_class.new(app) }
  let(:too_long) { (described_class::MAX_BODY_SIZE + 1).to_s }

  def status_for(content_type, content_length)
    env = Rack::MockRequest.env_for('/inbox', method: 'POST')
    env['CONTENT_TYPE'] = content_type
    env['CONTENT_LENGTH'] = content_length
    middleware.call(env).first
  end

  it 'refuses a JSON body longer than 2 MB before the application reads it' do
    ['application/json', 'application/json; charset=utf-8', 'application/activity+json',
     'application/ld+json; profile="https://www.w3.org/ns/activitystreams"', 'application/problem+json',
     'APPLICATION/JSON', 'text/x-json', 'application/jsonrequest'].each do |content_type|
      expect(status_for(content_type, too_long)).to eq(413), content_type
    end
  end

  it 'reads the media type the way Rails does, up to the first comma or semicolon' do
    ['application/json, text/plain', 'application/json,', ' application/json ,x', 'application/activity+json,application/json',
     'Application/JSON , x; charset=utf-8'].each do |content_type|
      expect(status_for(content_type, too_long)).to eq(413), content_type
    end
    expect(status_for('text/plain, application/json', too_long)).to eq(200)
  end

  it 'passes a JSON body of up to 2 MB' do
    expect(status_for('application/json', described_class::MAX_BODY_SIZE.to_s)).to eq(200)
    expect(status_for('application/activity+json', '512')).to eq(200)
  end

  it 'passes uploads and forms of any size' do
    ['multipart/form-data; boundary=x', 'application/x-www-form-urlencoded', 'application/octet-stream', nil].each do |content_type|
      expect(status_for(content_type, too_long)).to eq(200), content_type.inspect
    end
  end

  it 'passes a request without a body' do
    expect(status_for('application/json', nil)).to eq(200)
  end
end
