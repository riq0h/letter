# frozen_string_literal: true

require 'rails_helper'

# ブーストできるのは公開・未収載の投稿と、自分のフォロワー限定の投稿だけ(Mastodonと同じ)。
# 他人のフォロワー限定やDMは403、見えない投稿は404で断る
RSpec.describe Api::V1::StatusesController, type: :controller do
  let(:user) { create(:actor, local: true) }
  let(:author) { create(:actor, :remote) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end

  before do
    request.headers['Authorization'] = "Bearer #{access_token.token}"
    allow(SendActivityJob).to receive(:perform_later)
  end

  def remote_status(visibility)
    create(:activity_pub_object, :remote, actor: author, visibility: visibility)
  end

  def expect_refused(status, http_status)
    counts = -> { [Reblog.count, Activity.where(activity_type: 'Announce').count] }

    expect { post :reblog, params: { id: status.id } }.not_to(change { counts.call })

    expect(response).to have_http_status(http_status)
    expect(SendActivityJob).not_to have_received(:perform_later)
  end

  describe 'POST #reblog' do
    it "refuses to boost someone else's followers-only post with 403" do
      create(:follow, :accepted, actor: user, target_actor: author)

      expect_refused(remote_status('private'), :forbidden)
      expect(response.parsed_body['error']).to eq('This action is not allowed')
    end

    it 'refuses to boost a direct post we were mentioned in with 403' do
      status = remote_status('direct')
      Mention.create!(object: status, actor: user)

      expect_refused(status, :forbidden)
    end

    it 'refuses to boost our own direct post with 403' do
      expect_refused(create(:activity_pub_object, actor: user, visibility: 'direct'), :forbidden)
    end

    it 'answers 404 for a post we cannot see' do
      expect_refused(remote_status('private'), :not_found)
      expect(response.parsed_body['error']).to eq('Record not found')
    end

    it 'boosts public and unlisted posts' do
      %w[public unlisted].each do |visibility|
        status = remote_status(visibility)

        expect { post :reblog, params: { id: status.id } }.to change(Reblog, :count).by(1)
        expect(response).to have_http_status(:ok)
      end
    end

    it 'boosts our own followers-only post' do
      status = create(:activity_pub_object, actor: user, visibility: 'private')

      expect { post :reblog, params: { id: status.id } }.to change(Reblog, :count).by(1)
      expect(response).to have_http_status(:ok)
    end
  end
end
