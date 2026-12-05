# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProfilesController, type: :controller do
  let(:actor) { create(:actor, username: 'testuser', local: true) }

  describe 'GET #show' do
    it 'renders HTML page for frontend display' do
      get :show, params: { username: actor.username }

      expect(response.status).to eq(200)
      expect(response.content_type).to include('text/html')
    end

    context 'when request is from ActivityPub client' do
      before do
        request.headers['Accept'] = 'application/activity+json'
      end

      it 'returns ActivityPub JSON response' do
        get :show, params: { username: actor.username }

        expect(response.status).to eq(200)
        expect(response.content_type).to include('application/activity+json')
      end
    end
  end
end
