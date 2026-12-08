# frozen_string_literal: true

require 'rails_helper'

# ドメインをブロックする前に、外れるフォローとフォロワーの数を見せる。数は、ブロックしたときに
# AfterDomainBlockJob が外す関係(承認済みのフォロー・フォロワー)と同じでなければならない
RSpec.describe 'GET /api/v1/domain_blocks/preview' do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:headers) { bearer_headers_for(owner) }

  def account(name, domain)
    create(:actor, :remote, username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}")
  end

  def preview(domain)
    get '/api/v1/domain_blocks/preview', params: { domain: domain }, headers: headers
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  before do
    create(:follow, :accepted, actor: owner, target_actor: account('mika', 'noisy.example'))
    create(:follow, actor: owner, target_actor: account('rin', 'noisy.example'))
    create(:follow, :accepted, actor: account('sora', 'noisy.example'), target_actor: owner)
    create(:follow, :accepted, actor: account('nao', 'noisy.example'), target_actor: owner)
    create(:follow, actor: account('yui', 'noisy.example'), target_actor: owner)
    create(:follow, :accepted, actor: owner, target_actor: account('kai', 'quiet.example'))
    create(:follow, :accepted, actor: account('emi', 'quiet.example'), target_actor: owner)
  end

  it 'counts the accepted follows and followers that a block of the domain would end' do
    expect(preview('Noisy.Example')).to eq('following_count' => 1, 'followers_count' => 2)

    perform_enqueued_jobs(only: AfterDomainBlockJob) do
      post '/api/v1/domain_blocks', params: { domain: 'noisy.example' }, headers: headers
    end

    expect(Follow.where(actor: owner, accepted: true).count).to eq(1)
    expect(Follow.where(target_actor: owner, accepted: true).count).to eq(1)
    expect(preview('noisy.example')).to eq('following_count' => 0, 'followers_count' => 0)
  end

  it 'counts nothing for a domain the owner has no relationship with' do
    expect(preview('far.example')).to eq('following_count' => 0, 'followers_count' => 0)
  end
end
