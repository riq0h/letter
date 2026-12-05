# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PostsController, type: :controller do
  let(:actor) { create(:actor, username: 'testuser', local: true) }
  let(:activity_pub_object) { create(:activity_pub_object, actor: actor, local: true) }

  describe 'GET #show_html' do
    it 'renders HTML page for frontend display' do
      get :show_html, params: { username: actor.username, id: activity_pub_object.id }

      expect(response.status).to eq(200)
      expect(response.content_type).to include('text/html')
    end

    it 'returns 404 when post not found' do
      get :show_html, params: { username: actor.username, id: '999999' }

      expect(response.status).to eq(404)
    end
  end
end
