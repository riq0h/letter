# frozen_string_literal: true

require 'rails_helper'

# 本文から作る検索・表示用のテキスト(content_plaintext)は、実体参照を含まない文字そのもの。
# ActivityPubの source(mediaType: text/plain)にもこの値を出す
RSpec.describe ActivityPubObject do
  let(:owner) { create(:actor, local: true) }

  it 'keeps the characters of a post written by a client' do
    status = described_class.create!(actor: owner, object_type: 'Note', visibility: 'public', local: true,
                                     content: 'Tom & Jerry <3 "cheese"', content_from_client: true)

    expect(status.content_plaintext).to eq('Tom & Jerry <3 "cheese"')
    expect(status.to_activitypub['source']).to include('content' => 'Tom & Jerry <3 "cheese"', 'mediaType' => 'text/plain')
  end

  it 'decodes the entities of stored HTML' do
    status = create(:activity_pub_object, :note, actor: owner, content: '<p>Tom &amp; Jerry &lt;3</p>')

    expect(status.content_plaintext).to eq('Tom & Jerry <3')
  end
end
