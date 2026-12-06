# frozen_string_literal: true

require 'rails_helper'

RSpec.describe VapidKey do
  let(:ec_key) { OpenSSL::PKey::EC.generate('prime256v1') }

  def configure(public_key)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(public_key)
  end

  it 'gives the public key as the uncompressed point in URL-safe Base64' do
    configure(Base64.encode64(ec_key.to_pem))

    decoded = Base64.urlsafe_decode64(described_class.public_key)

    expect(decoded).to eq(ec_key.public_key.to_bn.to_s(2))
    expect(described_class.public_key).not_to include('=')
  end

  it 'gives nil instead of raising when the configured key is not a PEM' do
    configure('BDd3_hVL9fZi9Ybo2UUzA284WG5FZR30_95YeZJsiApwXKpNcF1rRPF3foIiBHXRdJI2Qhumhf6_LFTeZaNndIo')

    expect(described_class.public_key).to be_nil
  end
end
