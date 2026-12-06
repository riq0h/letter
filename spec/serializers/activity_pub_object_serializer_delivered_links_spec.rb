# frozen_string_literal: true

require 'rails_helper'

# 自分の投稿は、<p> で包み、リンクにサイトのCSSのclassを付けて保存している。
# 配送するHTMLでは、そのリンクも許可リストに収める
RSpec.describe ActivityPubObjectSerializer do
  let(:me) { create(:actor) }
  let(:stored_content) do
    '<p>see <a href="https://other.example/a" target="_blank" rel="noopener noreferrer" ' \
      'class="text-gray-500 hover:text-gray-700 transition-colors">other.example/a</a></p>'
  end

  it 'delivers the link of a stored local post without the site classes' do
    post = create(:activity_pub_object, actor: me, content: 'placeholder')
    post.update_column(:content, stored_content)

    fragment = Nokogiri::HTML5.fragment(described_class.new(post.reload).to_activitypub['content'])
    link = fragment.at_css('p > a')

    expect(link['href']).to eq('https://other.example/a')
    expect(link.text).to eq('other.example/a')
    expect(link['class']).to be_nil
    expect(link['rel'].split).to contain_exactly('nofollow', 'noopener')
    expect(fragment.text).to eq('see other.example/a')
  end
end
