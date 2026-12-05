# frozen_string_literal: true

require 'rails_helper'

# 認可の画面(表示・許可・拒否)から、スクリプトを実行できるスキームのredirect_uriへ送らない
RSpec.describe Doorkeeper::AuthorizationsController, type: :controller do
  render_views

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', scopes: 'read',
                                    confidential: false)
  end
  let(:params) do
    { client_id: application.uid, redirect_uri: application.redirect_uri, response_type: 'code',
      response_mode: 'form_post', scope: 'read' }
  end

  before do
    session[:current_user_id] = owner.id
    session[:web_session_id] = WebSession.activate(owner)
  end

  context 'when the registered redirect_uri is javascript:' do
    before { application.update_column(:redirect_uri, 'javascript://app.example/%0Aalert(1)') }

    it 'does not show the consent page' do
      get :new, params: params

      expect(response).to have_http_status(:bad_request)
    end

    it 'does not post an approval to the redirect_uri' do
      post :create, params: params

      expect(response).to have_http_status(:bad_request)
      expect(response.body).not_to include('javascript:')
    end

    it 'does not post a denial to the redirect_uri' do
      delete :destroy, params: params

      expect(response).to have_http_status(:bad_request)
      expect(response.body).not_to include('javascript:')
    end
  end

  # 拒否は、redirect_uriを登録済みのものと照合せずにそこへ送るので、登録していないURIでも止める
  it 'does not post a denial to a javascript: redirect_uri that is not registered' do
    ['javascript:alert(1)', ' javascript:alert(1)', "java\tscript:alert(1)"].each do |uri|
      delete :destroy, params: params.merge(redirect_uri: uri)

      expect(response).to have_http_status(:bad_request)
    end
  end

  it 'still posts an approval to an https redirect_uri' do
    post :create, params: params

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('https://app.example/callback')
  end
end
