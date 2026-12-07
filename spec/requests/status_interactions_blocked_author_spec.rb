# frozen_string_literal: true

require 'rails_helper'

# 自分がブロックした相手の投稿は、引用・ブースト・お気に入りできない。見えない投稿にはお気に入りできない
# (Mastodonの StatusPolicy の quote?・reblog?・favourite? と同じ。応答の状態と本文もMastodonと同じ)
RSpec.describe 'Interacting with posts of a blocked author', type: :request do
  let!(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }
  let(:author) { create(:actor, :remote) }
  let(:status) { create(:activity_pub_object, :remote, actor: author, visibility: 'public') }
  let(:quote_not_found) { 'The post you are trying to quote does not appear to exist.' }

  # 自分の側に残るもの(投稿・引用・ブースト・お気に入り)と、相手のサーバへ送る活動
  def traces
    [ActivityPubObject.where(actor: user).count, QuotePost.count, Reblog.count, Favourite.count,
     Activity.where(actor: user).count]
  end

  context 'when we block the author' do
    before do
      status
      create(:block, actor: user, target_actor: author)
    end

    it 'answers 404 to a new post quoting it, as for a missing post' do
      expect do
        post '/api/v1/statuses', params: { status: '引用', quoted_status_id: status.id }, headers: auth
      end.not_to(change { traces })

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq('error' => quote_not_found)
    end

    it 'answers 404 to a scheduled post quoting it' do
      expect do
        post '/api/v1/statuses', headers: auth,
                                 params: { status: '引用', quoted_status_id: status.id, scheduled_at: 1.hour.from_now.iso8601 }
      end.not_to change(ScheduledStatus, :count)

      expect(response).to have_http_status(:not_found)
    end

    it 'answers 404 to the quote endpoint' do
      expect { post "/api/v1/statuses/#{status.id}/quote", params: { status: '引用' }, headers: auth }
        .not_to(change { traces })

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq('error' => quote_not_found)
    end

    it 'answers 403 to a boost' do
      expect { post "/api/v1/statuses/#{status.id}/reblog", headers: auth }.not_to(change { traces })

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq('error' => 'This action is not allowed')
    end

    it 'answers 403 to a favourite' do
      expect { post "/api/v1/statuses/#{status.id}/favourite", headers: auth }.not_to(change { traces })

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq('error' => 'This action is not allowed')
    end
  end

  it 'answers 404 to a favourite of a post we cannot see' do
    hidden = create(:activity_pub_object, :remote, actor: author, visibility: 'private')

    expect { post "/api/v1/statuses/#{hidden.id}/favourite", headers: auth }.not_to(change { traces })

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq('error' => 'Record not found')
  end

  it 'still favourites a followers-only post of an account we follow' do
    create(:follow, :accepted, actor: user, target_actor: author)
    visible = create(:activity_pub_object, :remote, actor: author, visibility: 'private')

    expect { post "/api/v1/statuses/#{visible.id}/favourite", headers: auth }.to change(Favourite, :count).by(1)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['favourited']).to be(true)
  end
end
