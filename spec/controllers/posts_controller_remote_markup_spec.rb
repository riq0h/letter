# frozen_string_literal: true

require 'rails_helper'

# 投稿ページの返信欄に出る他サーバの表示名と本文から、属性やタグを差し込めない
RSpec.describe PostsController, type: :controller do
  render_views

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:post_record) { create(:activity_pub_object, actor: owner, content: 'hello') }
  let(:titles) do
    ['x>https://a.example/onmouseover=alert(1)//', '> @mallory@host.example', '> #tag']
  end

  before { allow(LinkPreview).to receive(:for_display) }

  def reply_from(display_name:, content:)
    replier = create(:actor, :remote, username: 'mallory', display_name: display_name)
    reply = create(:activity_pub_object, :remote, actor: replier, in_reply_to_ap_id: post_record.ap_id)
    # 他サーバからの編集(Update)と同じく、保存時の加工を通さない本文
    reply.update_column(:content, content)
    post_record.update_column(:replies_count, 1)
  end

  def rendered_page
    get :show_html, params: { username: owner.username, id: post_record.id }
    Nokogiri::HTML5(response.body)
  end

  def expect_no_injected_markup(page)
    expect(page.css('[onmouseover]')).to be_empty
    page.css('span[title]').each do |span|
      expect(span.attribute_nodes.map(&:name)).to eq(['title'])
      expect(span.css('a')).to be_empty
    end
  end

  it 'shows markup in a remote display name as text' do
    titles.each do |title|
      name = %(<span title="#{title}">hi</span>)
      reply_from(display_name: name, content: '<p>reply</p>')
      page = rendered_page

      expect_no_injected_markup(page)
      expect(page.css('span[title]')).to be_empty
      expect(page.text).to include(name)

      ActivityPubObject.where(in_reply_to_ap_id: post_record.ap_id).destroy_all
      Actor.where(username: 'mallory').destroy_all
    end
  end

  it 'drops the attribute of a remote reply body and does not link inside its value' do
    titles.each do |title|
      reply_from(display_name: 'Mallory', content: %(<span title="#{title}">hi</span>))
      page = rendered_page

      expect_no_injected_markup(page)
      expect(page.css('.post-reply-content span[title]')).to be_empty
      expect(page.css('.post-reply-content a')).to be_empty
      expect(page.at_css('.post-reply-content').text).to include('hi')

      ActivityPubObject.where(in_reply_to_ap_id: post_record.ap_id).destroy_all
      Actor.where(username: 'mallory').destroy_all
    end
  end

  it 'shows the math of a remote reply body as TeX' do
    math = '<math display="block" onclick="alert(1)"><semantics><mfrac><mi>a</mi><mi>b</mi></mfrac>' \
           '<annotation encoding="application/x-tex">\frac{a}{b} &lt; <a href="javascript:alert(2)">c</a></annotation></semantics></math>'
    reply_from(display_name: 'Mallory', content: "<p>so #{math} holds</p>")
    body = rendered_page.at_css('.post-reply-content')

    expect(body.text).to include('so $$\frac{a}{b} < c$$ holds')
    expect(body.css('math, a, [onclick]')).to be_empty
  end

  it 'still links a URL in the text of a remote reply body' do
    reply_from(display_name: 'Mallory', content: '<span>see</span> https://b.example/page')

    expect(rendered_page.css('.post-reply-content a').pluck('href')).to eq(['https://b.example/page'])
  end
end
