# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoteEmojiDiscoveryService do
  it 'ignores an emoji tag whose image is not an http(s) URL' do
    object = { 'tag' => [{ 'type' => 'Emoji', 'name' => ':blobcat:', 'icon' => { 'url' => 'javascript:alert(1)' } }] }

    described_class.new.extract_from_activitypub_object(object, 'remote.example')

    expect(CustomEmoji.where(domain: 'remote.example')).to be_empty
  end
end
