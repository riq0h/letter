# frozen_string_literal: true

require 'rails_helper'

# 同じ Idempotency-Key で送り直された投稿は、作り直さずに先に作った投稿を返す(Mastodonと同じ)
RSpec.describe 'Idempotency-Key on POST /api/v1/statuses', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def create_status(key, params = { status: 'hello' })
    headers = { 'Authorization' => "Bearer #{token.token}" }
    headers['Idempotency-Key'] = key if key
    post '/api/v1/statuses', params: params, headers: headers
  end

  def local_notes
    ActivityPubObject.where(actor: owner, local: true)
  end

  it 'returns the first status for a retry with the same key' do
    create_status('compose-1')
    expect(response).to have_http_status(:created)
    first_id = response.parsed_body['id']

    create_status('compose-1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['id']).to eq(first_id)
    expect(local_notes.count).to eq(1)
  end

  it 'creates separate statuses for different keys and without a key' do
    create_status('compose-1')
    create_status('compose-2')
    create_status(nil)
    create_status(nil)

    expect(local_notes.count).to eq(4)
  end

  it 'does not let another account reuse the key' do
    create_status('compose-1')
    other = create(:actor, username: 'other', local: true)
    other_token = Doorkeeper::AccessToken.create!(resource_owner_id: other.id, application: application, scopes: 'write',
                                                  expires_in: 2.hours)

    post '/api/v1/statuses', params: { status: 'mine' },
                             headers: { 'Authorization' => "Bearer #{other_token.token}", 'Idempotency-Key' => 'compose-1' }

    expect(response).to have_http_status(:created)
    expect(ActivityPubObject.where(actor: other).count).to eq(1)
  end

  it 'returns the first scheduled status for a retry with the same key' do
    params = { status: 'later', scheduled_at: 1.hour.from_now.iso8601 }
    create_status('compose-1', params)
    first_id = response.parsed_body['id']

    create_status('compose-1', params)

    expect(response.parsed_body['id']).to eq(first_id)
    expect(owner.scheduled_statuses.count).to eq(1)
  end

  it 'tries again after a request that failed' do
    create_status('compose-1', { status: '' })
    expect(response).to have_http_status(:unprocessable_content)

    create_status('compose-1')

    expect(response).to have_http_status(:created)
    expect(local_notes.count).to eq(1)
  end

  it 'asks to retry while the first request with the key is still being processed' do
    cache.write("idempotency:status:#{owner.id}:#{Digest::SHA256.hexdigest('compose-1')}:lock", true)

    create_status('compose-1')

    expect(response).to have_http_status(:service_unavailable)
    expect(local_notes.count).to eq(0)
  end

  it 'returns the first status when the first request finished just before the lock was taken' do
    create_status('compose-1')
    first_id = response.parsed_body['id']
    record_key = "idempotency:status:#{owner.id}:#{Digest::SHA256.hexdigest('compose-1')}"
    # 最初の確かめのときには、先の要求がまだ作り終えていなかったことにする
    first_read = true
    allow(cache).to receive(:read).and_wrap_original do |original, key, *args, **options|
      if key == record_key && first_read
        first_read = false
        next
      end

      original.call(key, *args, **options)
    end

    create_status('compose-1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['id']).to eq(first_id)
    expect(local_notes.count).to eq(1)
  end
end
