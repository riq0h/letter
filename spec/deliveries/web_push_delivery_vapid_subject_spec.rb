# frozen_string_literal: true

require 'rails_helper'

# プッシュサービスに送る VAPID の JWT の sub(送り手の連絡先)
RSpec.describe WebPushDelivery do
  # サーバが読む形式(PEMをBase64にした1行)の秘密鍵
  let(:private_key) { Base64.strict_encode64(OpenSSL::PKey::EC.generate('prime256v1').to_pem) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('VAPID_PRIVATE_KEY').and_return(private_key)
    allow(ENV).to receive(:[]).with('CONTACT_EMAIL').and_return(nil)
  end

  def subject_claim
    headers = described_class.send(:build_vapid_headers, 'https://push.example/send/abc')
    JWT.decode(headers[:authorization].delete_prefix('WebPush '), nil, false).first['sub']
  end

  it 'uses the contact email set in /config' do
    InstanceConfig.set('instance_contact_email', 'owner@letter.example')

    expect(subject_claim).to eq('mailto:owner@letter.example')
  end

  it 'uses CONTACT_EMAIL when /config has no contact email' do
    allow(ENV).to receive(:[]).with('CONTACT_EMAIL').and_return('admin@letter.example')

    expect(subject_claim).to eq('mailto:admin@letter.example')
  end

  it 'sends the URL of this server instead of an empty mailto: when no contact email is set' do
    expect(subject_claim).to eq(Rails.application.config.activitypub.base_url)
  end
end
