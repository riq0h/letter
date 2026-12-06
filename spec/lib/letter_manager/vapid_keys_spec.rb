# frozen_string_literal: true

require 'rails_helper'
require 'open3'
require Rails.root.join('lib/letter_manager/vapid_keys').to_s

# VAPID の鍵の作り方。管理ツール・rails webpush:generate_vapid_key・サーバの読み方が同じ形式であること
RSpec.describe LetterManager::VapidKeys do
  include VapidKeyHelper

  # サーバが VAPID の鍵を読むとき(購読の server_key と、送るときの署名)と同じ読み方で確かめる
  def expect_usable_by_server(keys)
    public_key, private_key = keys.values_at('VAPID_PUBLIC_KEY', 'VAPID_PRIVATE_KEY')
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(public_key)
    signing_key = OpenSSL::PKey::EC.new(Base64.decode64(private_key))

    expect(signing_key).to be_private
    expect(vapid_public_key).to eq(Base64.urlsafe_encode64(signing_key.public_key.to_bn.to_s(2), padding: false))
    expect(described_class.problem(public_key, private_key)).to be_nil
  end

  it 'makes keys the server can use' do
    expect_usable_by_server(described_class.generate)
  end

  it 'is what rails webpush:generate_vapid_key prints, the command the setup scripts point to' do
    output, status = Open3.capture2e('bin/rails', 'webpush:generate_vapid_key', chdir: Rails.root.to_s)

    expect(status).to be_success, output
    expect_usable_by_server(output.scan(/^(VAPID_\w+)=(\S+)$/).to_h)
  end

  it 'replaces the VAPID lines of .env and keeps the other lines' do
    keys = described_class.generate
    content = "ACTIVITYPUB_DOMAIN=letter.example\nVAPID_PUBLIC_KEY=old-public\n# comment\nVAPID_PRIVATE_KEY=old-private\n"

    replaced = described_class.replace_in_env(content, keys)

    expect(replaced).to eq("ACTIVITYPUB_DOMAIN=letter.example\n# comment\n" \
                           "VAPID_PUBLIC_KEY=#{keys['VAPID_PUBLIC_KEY']}\nVAPID_PRIVATE_KEY=#{keys['VAPID_PRIVATE_KEY']}\n")
  end
end
