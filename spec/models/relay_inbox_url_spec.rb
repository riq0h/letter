# frozen_string_literal: true

require 'rails_helper'

# リレーの受信箱のURLは、入力されたものを末尾の / だけ除いて使う。ドメインだけのときは /inbox とみなす
RSpec.describe Relay do
  def inbox_url_for(input)
    create(:relay, inbox_url: input).inbox_url
  end

  it 'drops a trailing slash instead of adding another /inbox' do
    expect(inbox_url_for('https://relay.example.com/inbox/')).to eq('https://relay.example.com/inbox')
  end

  it 'keeps an inbox that is not at /inbox' do
    expect(inbox_url_for('https://relay.example.com/shared')).to eq('https://relay.example.com/shared')
  end

  it 'takes /inbox for a domain given with a trailing slash' do
    expect(inbox_url_for('https://relay.example.com/')).to eq('https://relay.example.com/inbox')
  end
end
