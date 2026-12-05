# frozen_string_literal: true

require 'rails_helper'

# ActivityPubの文書として受け入れるContent-Type(Mastodonの valid_activitypub_content_type? と同じ)
RSpec.describe ActivityPubContentType do
  it 'accepts application/activity+json, with or without parameters' do
    expect(described_class.acceptable?('application/activity+json')).to be(true)
    expect(described_class.acceptable?('application/activity+json; charset=utf-8')).to be(true)
    expect(described_class.acceptable?('Application/Activity+JSON')).to be(true)
  end

  it 'accepts application/ld+json with the ActivityStreams profile' do
    expect(described_class.acceptable?('application/ld+json; profile="https://www.w3.org/ns/activitystreams"')).to be(true)
    expect(described_class.acceptable?(
             'application/ld+json; charset=utf-8; profile="https://w3id.org/security/v1 https://www.w3.org/ns/activitystreams"'
           )).to be(true)
  end

  it 'refuses other types' do
    ['application/json', 'text/plain', 'text/html', 'application/ld+json',
     'application/ld+json; profile="https://schema.example/other"', '', nil].each do |content_type|
      expect(described_class.acceptable?(content_type)).to be(false), content_type.inspect
    end
  end
end
