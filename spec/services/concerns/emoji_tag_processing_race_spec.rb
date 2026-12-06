# frozen_string_literal: true

require 'rails_helper'

# 同じ絵文字を使った文書が同時に届き、ほかの処理が先に絵文字を作ったときも、その絵文字を使って取り込む
RSpec.describe EmojiTagProcessing do
  let(:processor) do
    Class.new do
      include EmojiTagProcessing

      public :process_emoji_tags
    end.new
  end
  let(:tag) do
    { 'type' => 'Emoji', 'name' => ':fox:', 'icon' => { 'type' => 'Image', 'url' => 'https://remote.example/fox-v2.png' } }
  end

  it 'uses the emoji that another process created in the meantime and takes the image of the new document' do
    created_meanwhile = create(:custom_emoji, :remote, shortcode: 'fox', domain: 'remote.example',
                                                       image_url: 'https://remote.example/fox.png')
    # 探したときにはまだ無く、作ろうとしたときには、ほかの処理が作り終えていた
    allow(CustomEmoji).to receive(:find_by).and_call_original
    allow(CustomEmoji).to receive(:find_by).with(shortcode: 'fox', domain: 'remote.example')
                                           .and_return(nil, created_meanwhile)

    processor.process_emoji_tags([tag], domain: 'remote.example')

    expect(CustomEmoji.where(shortcode: 'fox', domain: 'remote.example').count).to eq(1)
    expect(created_meanwhile.reload[:image_url]).to eq('https://remote.example/fox-v2.png')
  end
end
