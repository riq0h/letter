# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EmojiTagProcessing do
  let(:processor) do
    Class.new do
      include EmojiTagProcessing

      public :process_emoji_tags
    end.new
  end

  def emoji_tag(url)
    { 'type' => 'Emoji', 'name' => ':blobcat:', 'icon' => { 'type' => 'Image', 'url' => url } }
  end

  def saved_emoji
    CustomEmoji.find_by(shortcode: 'blobcat', domain: 'remote.example')
  end

  it 'saves an emoji with an https image' do
    processor.process_emoji_tags([emoji_tag('https://remote.example/blobcat.png')], domain: 'remote.example')

    expect(saved_emoji.image_url).to eq('https://remote.example/blobcat.png')
  end

  it 'ignores an emoji whose image is not an http(s) URL' do
    processor.process_emoji_tags([emoji_tag('javascript:alert(1)')], domain: 'remote.example')

    expect(saved_emoji).to be_nil
  end

  it 'keeps the stored image when an update brings an invalid URL' do
    create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'remote.example',
                                   image_url: 'https://remote.example/blobcat.png')

    processor.process_emoji_tags([emoji_tag('https://remote.example/x.png" onerror="alert(1)')], domain: 'remote.example')

    expect(saved_emoji.image_url).to eq('https://remote.example/blobcat.png')
  end
end
