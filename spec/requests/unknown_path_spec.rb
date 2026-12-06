# frozen_string_literal: true

require 'rails_helper'

# 存在しないURLへのリクエストには、メソッドによらず404を返す
RSpec.describe 'Requests to paths that do not exist', type: :request do
  around do |example|
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  it 'answers 404 to a POST without asking for a CSRF token' do
    post '/xml', params: { name: 'probe' }

    expect(response).to have_http_status(:not_found)
  end

  it 'still asks for a CSRF token on forms that exist' do
    owner = create(:actor, local: true, password: 'correct-horse-battery')

    post '/login', params: { username: owner.username, password: 'correct-horse-battery' }

    expect(response).to have_http_status(:unprocessable_content)
    get '/config'
    expect(response).to redirect_to('/login')
  end
end
