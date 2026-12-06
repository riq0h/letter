# frozen_string_literal: true

require 'rails_helper'

# 設定画面で項目を空にして保存すると、その項目は既定値に戻る
RSpec.describe 'Clearing a setting on the config page', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }

  before do
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
    InstanceConfig.set('blog_footer', 'Old footer')
    InstanceConfig.set('instance_name', 'My place')
  end

  it 'removes the stored value and keeps the other settings' do
    patch '/config', params: { config: { blog_footer: '', instance_name: 'My place' } }

    expect(response).to redirect_to('/config')
    expect(InstanceConfig.where(config_key: 'blog_footer')).to be_empty
    expect(InstanceConfig.get('blog_footer')).to eq(Rails.application.config.blog_footer)
    expect(InstanceConfig.get('instance_name')).to eq('My place')
  end
end
