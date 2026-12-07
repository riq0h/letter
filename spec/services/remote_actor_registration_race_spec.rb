# frozen_string_literal: true

require 'rails_helper'

# 同じアカウントについての2つのリクエストが同時に届くと、両方がアカウントを登録しようとし、
# 後のほうは先に登録された分とぶつかる。その場合は先に登録されたアカウントを使い、失敗させない
RSpec.describe 'Registering a remote account that another request registers at the same time' do # rubocop:disable RSpec/DescribeClass
  let(:ap_id) { 'https://origin.example/users/carol' }
  let(:actor_data) do
    { 'id' => ap_id, 'type' => 'Person', 'preferredUsername' => 'carol', 'inbox' => "#{ap_id}/inbox", 'outbox' => "#{ap_id}/outbox",
      'publicKey' => { 'publicKeyPem' => OpenSSL::PKey::RSA.new(2048).public_key.to_pem } }
  end

  def register_meanwhile
    create(:actor, :remote, username: 'carol', domain: 'origin.example', ap_id: ap_id)
  end

  it 'uses the account registered while the document was being fetched' do
    fetcher = ActorFetcher.new
    allow(fetcher).to receive(:validate_url_for_ssrf!).and_return(true)
    allow(fetcher).to receive(:fetch_actor_data) do
      register_meanwhile
      actor_data
    end

    result = fetcher.fetch_and_create(ap_id)

    expect(result).to eq(Actor.find_by(ap_id: ap_id))
    expect(Actor.where(ap_id: ap_id).count).to eq(1)
  end

  it 'uses the account registered between looking for it and saving it' do
    registered = nil
    allow(Actor).to receive(:create!).and_wrap_original do |create, *args|
      registered ||= register_meanwhile
      create.call(*args)
    end

    result = RemoteActorRecorder.create!(actor_data)

    expect(result).to eq(registered)
    expect(Actor.where(ap_id: ap_id).count).to eq(1)
  end
end
