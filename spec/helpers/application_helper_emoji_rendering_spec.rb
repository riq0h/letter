# frozen_string_literal: true

require 'rails_helper'

# 公開ページの本文・表示名の描画(無害化・リンク化 → 絵文字の差し込み)を通しても、
# 絵文字のデータから属性やタグを差し込めない
RSpec.describe ApplicationHelper, type: :helper do
  let(:invalid_url) { 'https://a.example/x.png?>https://b.example/onerror=alert(1)//' }

  before do
    create(:custom_emoji, :remote, shortcode: 'blobcat', domain: 'remote.example',
                                   image_url: 'https://remote.example/blobcat.png')
    # 受信時の確認を通っていない値が保存されている絵文字
    create(:custom_emoji, :remote, shortcode: 'gt', domain: 'remote.example').update_column(:image_url, invalid_url)
  end

  def render_content(text)
    Nokogiri::HTML5.fragment(helper.send(:parse_content_for_frontend, text, domain: 'remote.example'))
  end

  it 'renders a valid emoji in a display name' do
    expect(render_content('name :blobcat:').css('img.custom-emoji').size).to eq(1)
  end

  it 'does not render an emoji with an invalid stored URL in a display name' do
    fragment = render_content('name :gt:')

    expect(fragment.css('[onerror]')).to be_empty
    expect(fragment.css('img')).to be_empty
  end

  it 'does not render an emoji with an invalid stored URL in a remote post' do
    fragment = render_content('<p>post :gt: :blobcat:</p>')

    expect(fragment.css('[onerror]')).to be_empty
    expect(fragment.css('img').size).to eq(1)
  end

  it 'does not replace a shortcode inside an attribute of a remote post' do
    fragment = render_content('<p><a href="https://remote.example/:blobcat:">link</a> :blobcat:</p>')

    expect(fragment.at_css('a')['href']).to eq('https://remote.example/:blobcat:')
    expect(fragment.css('img').size).to eq(1)
  end
end
