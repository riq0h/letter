# frozen_string_literal: true

require 'rails_helper'

# http(s)以外の識別子・URLは受け入れない(Mastodonと同じ)
RSpec.describe ActivityPubOrigin do
  describe '.same_host?' do
    it 'never matches an identifier that is not http(s)' do
      expect(described_class.same_host?('javascript://remote.example/%0Aalert(1)', 'https://remote.example/users/a'))
        .to be(false)
      expect(described_class.same_host?('https://remote.example/notes/1', 'https://remote.example/users/a')).to be(true)
    end
  end

  describe '.http_url' do
    it 'takes an http(s) URL from a string, a Link object or an array' do
      expect(described_class.http_url('https://remote.example/a')).to eq('https://remote.example/a')
      expect(described_class.http_url({ 'type' => 'Link', 'href' => 'https://remote.example/b' })).to eq('https://remote.example/b')
      expect(described_class.http_url(['javascript:alert(1)', { 'href' => 'https://remote.example/c' }]))
        .to eq('https://remote.example/c')
      expect(described_class.http_url('https://remote.example/a b.png')).to eq('https://remote.example/a b.png')
    end

    it 'gives nothing for other schemes and shapes' do
      ['javascript://remote.example/%0Aalert(1)', 'data:text/html,x', { 'href' => 'ftp://remote.example/a' }, 42, nil]
        .each do |value|
          expect(described_class.http_url(value)).to be_nil, value.inspect
        end
    end
  end
end
