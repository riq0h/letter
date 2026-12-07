# frozen_string_literal: true

require 'rails_helper'

# Webページの本文には、Mastodonと同じスキームのリンクを残す
RSpec.describe 'Link schemes of a remote post on web pages', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) { create(:actor, :remote, username: 'kana') }
  let(:magnet) { 'magnet:?xt=urn:btih:c12fe1c06bba254a9dc9f519b335aa7c1367a88a&dn=notes&tr=https://tracker.example/announce' }
  let(:content) do
    '<p><a href="gemini://capsule.example/log.gmi">capsule</a> ' \
      "<a href=\"#{CGI.escapeHTML(magnet)}\">notes</a> <a href=\"javascript:alert(1)\">click</a></p>"
  end
  let(:boosted) { create(:activity_pub_object, :remote, actor: author, content: content) }

  it 'keeps gemini: and magnet: links and removes a javascript: link' do
    Reblog.create!(actor: owner, object: boosted)

    get root_path

    body = response.parsed_body.at_xpath("//article//*[a[normalize-space(.)='capsule']]")
    expect(body.css('a').map { |link| [link.text, link['href']] })
      .to eq([['capsule', 'gemini://capsule.example/log.gmi'], ['notes', magnet]])
    expect(body.css('a').pluck('rel', 'target').uniq).to eq([['nofollow noopener', '_blank']])
    expect(body.text.squish).to eq('capsule notes click')
  end
end
