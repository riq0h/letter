# frozen_string_literal: true

require 'rails_helper'

# 検索・ActivityPubの source・ページの説明に使う本文の文字列(content_plaintext)。段落の境と改行を残し、
# 実体参照は文字に戻す。自分の投稿は、書かれた文のまま
RSpec.describe ActivityPubObject do
  let(:owner) { create(:actor, local: true) }
  let(:remote_actor) { create(:actor, :remote) }

  it 'keeps the paragraphs and line breaks of a post of another server as line breaks' do
    status = create(:activity_pub_object, :note, actor: remote_actor, local: false, ap_id: 'https://remote.example.com/notes/1',
                                                 content: '<p>first line<br>second line</p><p>tea &amp; cake</p>')

    expect(status.content_plaintext).to eq("first line\nsecond line\ntea & cake")
  end

  it 'keeps the text of an own post as written, and gives it to other servers as the source' do
    status = StatusCreationService.new(owner, { status: "line one\nline two & <b>bold</b>" }).call

    expect(status.reload.content_plaintext).to eq("line one\nline two & <b>bold</b>")
    expect(status.to_activitypub.dig('source', 'content')).to eq("line one\nline two & <b>bold</b>")
  end

  it 'does not rebuild the text when the post is saved without a change of content' do
    status = StatusCreationService.new(owner, { status: "line one\nline two" }).call

    status.reload.update!(sensitive: true)

    expect(status.reload.content_plaintext).to eq("line one\nline two")
  end
end
