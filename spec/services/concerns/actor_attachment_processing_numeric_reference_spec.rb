# frozen_string_literal: true

require 'rails_helper'

# 数値文字参照のうち、文字にできない符号位置(NUL・サロゲート・Unicodeの範囲外)は参照のまま残す
RSpec.describe ActorAttachmentProcessing do
  let(:decoder) do
    Class.new do
      include ActorAttachmentProcessing

      public :decode_html_entities
    end.new
  end

  it 'decodes ordinary references' do
    expect(decoder.decode_html_entities('&#12354;&#x3044;&#128512;')).to eq('あい😀')
  end

  it 'keeps the structural characters as references' do
    expect(decoder.decode_html_entities('&#60;b&#62; &#x26; &#x3C;')).to eq('&#60;b&#62; &#x26; &#x3C;')
  end

  it 'keeps NUL, surrogates and out-of-range code points as references' do
    text = 'a&#0;b&#55296;c&#xDFFF;d&#x110000;e&#99999999999;f&#x0;'

    decoded = decoder.decode_html_entities(text)

    expect(decoded).to eq(text)
    expect(decoded).to be_valid_encoding
  end

  it 'saves a post of this server whose content has a surrogate reference' do
    author = create(:actor, local: true)

    post = create(:activity_pub_object, actor: author, content: '<p>broken &#55296; text &#12354;</p>')

    expect(post.reload.content).to include('&#55296;').and include('あ')
    expect(post.content).to be_valid_encoding
  end
end
