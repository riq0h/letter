# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OauthTokenCleanupJob do
  let(:owner) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', scopes: 'read')
  end

  def token(**attributes)
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read', **attributes)
  end

  def grant(**attributes)
    Doorkeeper::AccessGrant.create!(resource_owner_id: owner.id, application: application, scopes: 'read',
                                    redirect_uri: 'https://app.example/callback', expires_in: 600, **attributes)
  end

  it 'removes tokens revoked more than a day ago together with their push subscriptions' do
    old = token(revoked_at: 2.days.ago)
    create(:web_push_subscription, actor: owner, access_token: old)
    recent = token(revoked_at: 1.hour.ago)
    active = token
    expired = token(expires_in: 60, created_at: 3.days.ago, use_refresh_token: true)

    described_class.perform_now

    expect(Doorkeeper::AccessToken.ids).to contain_exactly(recent.id, active.id, expired.id)
    expect(WebPushSubscription.count).to eq(0)
  end

  it 'removes used and expired authorization codes older than a day' do
    grant(created_at: 2.days.ago, revoked_at: 2.days.ago)
    grant(created_at: 2.days.ago)
    fresh = grant
    long_lived = grant(created_at: 2.days.ago, expires_in: 7.days.to_i)

    described_class.perform_now

    expect(Doorkeeper::AccessGrant.ids).to contain_exactly(fresh.id, long_lived.id)
  end
end
