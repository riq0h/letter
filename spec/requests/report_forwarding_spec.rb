# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントの通報は、転送を選んだときだけ、相手のサーバへFlagとして送る。
# letterは通報を受けて裁かないので、転送しない通報は受け付けない
RSpec.describe 'POST /api/v1/reports', type: :request do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor) }
  let(:target) { create(:actor, :remote, shared_inbox_url: 'https://remote.example.com/inbox') }
  let(:headers) { bearer_headers_for(owner) }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) do |activity:, target_inbox:, signing_actor:|
      sent << { activity: activity, inbox: target_inbox, signer: signing_actor }
      { success: true, code: 202 }
    end
  end

  def report(params)
    perform_enqueued_jobs { post '/api/v1/reports', params: params, headers: headers, as: :json }
  end

  it 'sends a Flag with the account, the chosen posts and the comment to the inbox of the account' do
    status = create(:activity_pub_object, :remote, actor: target, ap_id: 'https://remote.example.com/notes/1')
    create(:activity_pub_object, :remote, actor: target, ap_id: 'https://remote.example.com/notes/2')

    # Phanpy(report-modal)の形
    report(account_id: target.id.to_s, status_ids: [status.id.to_s], category: 'spam',
           comment: 'Spam replies to many people', forward: true)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(
      'action_taken' => false, 'action_taken_at' => nil, 'category' => 'spam',
      'comment' => 'Spam replies to many people', 'forwarded' => true,
      'status_ids' => [status.id.to_s], 'rule_ids' => nil, 'collection_ids' => []
    )
    expect(response.parsed_body['id']).to be_a(String)
    expect(response.parsed_body['target_account']).to include('id' => target.id.to_s, 'acct' => target.acct)

    expect(sent.size).to eq(1)
    expect(sent.first[:inbox]).to eq(target.inbox_url)
    expect(sent.first[:signer]).to eq(owner)
    expect(sent.first[:activity]).to include(
      'type' => 'Flag', 'actor' => owner.ap_id, 'content' => 'Spam replies to many people',
      'object' => [target.ap_id, status.ap_id]
    )
    expect(sent.first[:activity]['id']).to start_with(Rails.application.config.activitypub.base_url)
  end

  {
    'Elk (ReportModal)' => { status_ids: [], comment: '', category: 'other', rule_ids: nil, forward: true },
    'Moshidon (ReportCommentFragment)' => {
      status_ids: nil, collection_ids: nil, comment: nil, category: 'spam', rule_ids: nil, forward: true
    }
  }.each do |client, params|
    it "accepts the report as #{client} sends it" do
      report(params.merge(account_id: target.id.to_s))

      expect(response).to have_http_status(:ok)
      expect(sent.pluck(:activity))
        .to contain_exactly(include('type' => 'Flag', 'object' => [target.ap_id], 'content' => ''))
    end
  end

  {
    'forward is off' => { forward: false },
    'forward is left out' => {},
    'the domains to forward to leave out the server of the account' => {
      forward: true, forward_to_domains: ['other.example']
    }
  }.each do |condition, params|
    it "sends nothing and asks to forward the report when #{condition}" do
      report(params.merge(account_id: target.id.to_s, comment: 'Spam', category: 'spam'))

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to include('remote.example.com への転送を選んでください')
      expect(sent).to be_empty
    end
  end

  it 'refuses to report the owner' do
    report(account_id: owner.id.to_s, comment: 'Spam', forward: true)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body['error']).to eq('自分のアカウントは通報できません')
    expect(sent).to be_empty
  end

  it 'sends nothing when a chosen post belongs to someone else' do
    other_status = create(:activity_pub_object, :remote, actor: create(:actor, :remote),
                                                         ap_id: 'https://remote.example.com/notes/3')

    report(account_id: target.id.to_s, status_ids: [other_status.id.to_s], forward: true)

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body['error']).to eq('選んだ投稿が見つかりません')
    expect(sent).to be_empty
  end

  # Elkはプロフィールの投稿(ブーストも混ざる)から選ばせ、ブーストにはタイムラインのIDを使う
  it "sends the boost's URI when a boost by the account is chosen" do
    status = create(:activity_pub_object, :remote, actor: target, ap_id: 'https://remote.example.com/notes/1')
    boost = create(:reblog, actor: target, ap_id: 'https://remote.example.com/activities/announce-1')

    report(account_id: target.id.to_s, status_ids: [boost.timeline_id, status.id.to_s], forward: true)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['status_ids']).to eq([boost.timeline_id, status.id.to_s])
    expect(sent.pluck(:activity))
      .to contain_exactly(include('object' => [target.ap_id, boost.ap_id, status.ap_id]))
  end

  {
    'a breach of the rules is chosen' => { category: 'violation' },
    'rules are chosen' => { category: 'spam', rule_ids: ['1'] },
    'the comment is longer than 2,000 characters' => { category: 'spam', comment: 'a' * 2_001 }
  }.each do |condition, params|
    it "sends nothing when #{condition}" do
      report(params.merge(account_id: target.id.to_s, forward: true))

      expect(response).to have_http_status(:unprocessable_content)
      expect(sent).to be_empty
    end
  end

  it 'accepts a comment of 2,000 characters' do
    report(account_id: target.id.to_s, category: 'spam', comment: 'a' * 2_000, forward: true)

    expect(response).to have_http_status(:ok)
    expect(sent.pluck(:activity)).to contain_exactly(include('content' => 'a' * 2_000))
  end

  it 'refuses a suspended account before asking to forward the report' do
    target.update!(suspended: true)

    report(account_id: target.id.to_s, comment: 'Spam')

    expect(response).to have_http_status(:not_found)
    expect(sent).to be_empty
  end
end
