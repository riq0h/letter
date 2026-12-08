# frozen_string_literal: true

require 'rails_helper'

# 設定画面(/config)でのプロフィールの補足情報の保存
RSpec.describe 'Profile fields on the config page', type: :request do
  let(:user) { create(:actor, password: 'correct-horse-battery') }

  before do
    user.update!(fields: [{ 'name' => 'Site', 'value' => 'https://site.example' }].to_json)
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  def submit(fields)
    patch '/config', params: { config: { instance_name: 'letter' }, actor: { display_name: user.display_name, fields: fields } }
  end

  it 'saves the rows that have a name or a value' do
    submit([{ name: 'Blog', value: 'https://blog.example' }, { name: '', value: '' }])

    expect(response).to redirect_to('/config')
    expect(JSON.parse(user.reload.fields)).to eq([{ 'name' => 'Blog', 'value' => 'https://blog.example' }])
  end

  it 'removes every field when all rows are left empty, and shows one empty row again' do
    submit([{ name: '', value: '' }])

    expect(response).to redirect_to('/config')
    expect(user.reload.fields).to be_nil

    get '/config'
    expect(response.body.scan('name="actor[fields][][name]"').size).to be >= 1
  end

  it 'sends an Update when only the fields change', :memory_cache do
    expect { submit([{ name: 'Blog', value: 'https://blog.example' }]) }
      .to have_enqueued_job(SendProfileUpdateJob).with(user.id)
  end
end
