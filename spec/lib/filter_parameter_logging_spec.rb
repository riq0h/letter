# frozen_string_literal: true

require 'rails_helper'

# ログの「Parameters:」に秘密の値を出さない
RSpec.describe 'Parameter filtering' do # rubocop:disable RSpec/DescribeClass
  let(:filter) { ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters) }

  it 'hides the keys of a Web Push subscription' do
    filtered = filter.filter('subscription' => { 'endpoint' => 'https://push.example/endpoint',
                                                 'keys' => { 'auth' => 'auth-secret', 'p256dh' => 'public-key' } })

    expect(filtered['subscription']['keys']).to eq('auth' => '[FILTERED]', 'p256dh' => '[FILTERED]')
    expect(filtered['subscription']['endpoint']).to eq('https://push.example/endpoint')
  end

  it 'hides the authorization code of OAuth' do
    expect(filter.filter('grant_type' => 'authorization_code', 'code' => 'abc')).to include('code' => '[FILTERED]')
  end

  it 'leaves names that only contain those words' do
    filtered = filter.filter('shortcode' => 'blob', 'author' => 'someone', 'language_code' => 'ja')

    expect(filtered).to eq('shortcode' => 'blob', 'author' => 'someone', 'language_code' => 'ja')
  end
end
