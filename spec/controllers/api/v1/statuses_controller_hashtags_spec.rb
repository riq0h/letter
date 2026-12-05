# frozen_string_literal: true

require 'rails_helper'

# 投稿のハッシュタグとメンションは、保存のときに本文から取り出したものだけにする。
# HTMLにした後の本文を読み直さないので、実体参照(&#39;)やリンク先のURLからタグを作らない
RSpec.describe Api::V1::StatusesController, type: :controller do
  let(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end

  before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

  def created_status
    ActivityPubObject.find(response.parsed_body['id'])
  end

  describe 'POST #create' do
    it 'attaches only the hashtag written in the text, not one made from the escaped apostrophe' do
      post :create, params: { status: "It's #ruby" }

      expect(response).to have_http_status(:created)
      expect(created_status.tags.pluck(:name)).to eq(['ruby'])
      expect(response.parsed_body['tags'].pluck('name')).to eq(['ruby'])
    end

    it 'does not attach tags from a URL fragment, a # inside a word or numbers only' do
      post :create, params: { status: 'https://example.com/page#section issue#12 C#で書いた #123' }

      expect(response).to have_http_status(:created)
      expect(created_status.tags).to be_empty
    end

    it 'ignores a mentions parameter, which the Mastodon API does not have' do
      create(:actor, local: true, username: 'bob')

      post :create, params: { status: 'hello', mentions: ['bob'] }

      expect(response).to have_http_status(:created)
      expect(created_status.mentions).to be_empty
    end

    it 'takes mentions from the text' do
      bob = create(:actor, local: true, username: 'bob')

      post :create, params: { status: 'hello @bob' }

      expect(created_status.mentioned_actors).to eq([bob])
    end
  end
end
