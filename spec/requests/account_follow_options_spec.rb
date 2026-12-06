# frozen_string_literal: true

require 'rails_helper'

# フォローごとの設定(reblogs / notify / languages)を保存して relationship で返す
# (Mastodonの FollowService と REST::RelationshipSerializer と同じ)
RSpec.describe 'Follow options' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write follow',
                                    expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{token.token}" } }

  def follow(as: nil, **params)
    post "/api/v1/accounts/#{remote.id}/follow", params: params, headers: auth, as: as
    response.parsed_body
  end

  def relationship
    get '/api/v1/accounts/relationships', params: { id: [remote.id] }, headers: auth
    response.parsed_body.first
  end

  def saved
    owner.follows.find_by(target_actor: remote)
  end

  describe 'a new follow' do
    it 'shows boosts, does not notify and accepts all languages by default' do
      expect(follow).to include('requested' => true, 'showing_reblogs' => true, 'notifying' => false, 'languages' => nil)
      expect(saved).to have_attributes(show_reblogs: true, notify: false, languages: nil)
    end

    it 'saves the options sent as form values' do
      body = follow(reblogs: 'false', notify: 'true', languages: %w[ja en])

      expect(body).to include('showing_reblogs' => false, 'notifying' => true, 'languages' => %w[ja en])
      expect(saved).to have_attributes(show_reblogs: false, notify: true, languages: %w[ja en])
    end

    it 'saves the options sent as JSON' do
      follow(as: :json, reblogs: false, notify: true, languages: ['ja'])

      expect(saved).to have_attributes(show_reblogs: false, notify: true, languages: ['ja'])
    end

    it 'refuses values that are not language codes' do
      follow(languages: ['not a language'])

      expect(response).to have_http_status(:unprocessable_content)
      expect(saved).to be_nil
    end
  end

  describe 'an existing follow' do
    before { create(:follow, :accepted, actor: owner, target_actor: remote) }

    it 'returns the saved options in the relationship' do
      saved.update!(show_reblogs: false, notify: true, languages: ['ja'])

      expect(relationship).to include('following' => true, 'showing_reblogs' => false, 'notifying' => true,
                                      'languages' => ['ja'])
    end

    it 'changes only the options that are sent' do
      follow(notify: 'true')
      expect(saved).to have_attributes(show_reblogs: true, notify: true, languages: nil)

      body = follow(reblogs: 'false')
      expect(saved).to have_attributes(show_reblogs: false, notify: true)
      expect(body).to include('following' => true, 'showing_reblogs' => false, 'notifying' => true)
    end

    it 'keeps the options when none is sent' do
      saved.update!(show_reblogs: false, notify: true, languages: ['ja'])

      follow

      expect(saved).to have_attributes(show_reblogs: false, notify: true, languages: ['ja'])
    end

    it 'accepts all languages again when an empty list is sent' do
      saved.update!(languages: ['ja'])

      follow(languages: [''])

      expect(saved.languages).to be_nil
      expect(relationship['languages']).to be_nil
    end

    it 'refuses values that are not language codes and keeps the saved ones' do
      saved.update!(languages: ['ja'])

      follow(languages: ['<script>'])

      expect(response).to have_http_status(:unprocessable_content)
      expect(saved.languages).to eq(['ja'])
    end

    it 'does not send the follow again' do
      expect { follow(notify: 'true') }.not_to have_enqueued_job(SendFollowJob)
    end
  end

  it 'changes the options of a pending follow request' do
    create(:follow, actor: owner, target_actor: remote, accepted: false)

    body = follow(reblogs: 'false', notify: 'true')

    expect(body).to include('following' => false, 'requested' => true, 'showing_reblogs' => false, 'notifying' => true)
  end

  it 'reports no options for an account that is not followed' do
    expect(relationship).to include('following' => false, 'showing_reblogs' => false, 'notifying' => false,
                                    'languages' => nil)
  end

  describe 'accounts that cannot be followed (FollowService#following_not_allowed?)' do
    it 'refuses a blocked account' do
      create(:block, actor: owner, target_actor: remote)

      follow

      expect(response).to have_http_status(:forbidden)
      expect(saved).to be_nil
    end

    it 'refuses an account that blocks the user' do
      create(:block, actor: remote, target_actor: owner)

      follow

      expect(response).to have_http_status(:forbidden)
      expect(saved).to be_nil
    end

    it 'refuses an account of a blocked domain' do
      create(:domain_block, actor: owner, domain: 'remote.example')

      follow

      expect(response).to have_http_status(:forbidden)
      expect(saved).to be_nil
    end
  end

  it 'carries the options over to the new account of a moved account' do
    create(:follow, :accepted, actor: owner, target_actor: remote, show_reblogs: false, notify: true, languages: ['ja'])
    target = create(:actor, :remote, raw_data: { 'alsoKnownAs' => [remote.ap_id] }.to_json)
    allow(ActorFetcher).to receive(:new).and_return(instance_double(ActorFetcher, refresh: target))

    ProcessAccountMoveJob.perform_now(remote.id, target.ap_id)

    expect(owner.follows.find_by(target_actor: target)).to have_attributes(show_reblogs: false, notify: true, languages: ['ja'])
  end
end
