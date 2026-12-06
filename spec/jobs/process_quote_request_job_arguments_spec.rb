# frozen_string_literal: true

require 'rails_helper'

# 受信したQuoteRequestは、応答に要る値だけをジョブに渡す。埋め込まれた引用の投稿も、取得できないときに使える
RSpec.describe ProcessQuoteRequestJob do
  include ActiveJob::TestHelper

  let(:owner) { create(:actor) }
  let(:quoted) { create(:activity_pub_object, actor: owner) }
  let(:requester) { create(:actor, :remote) }
  let(:quoting_uri) { "https://remote.example.com/users/#{requester.username}/statuses/1" }
  let(:sender) { instance_double(ActivitySender) }
  let(:sent) { [] }
  let(:quoting_note) do
    { 'id' => quoting_uri, 'type' => 'Note', 'attributedTo' => requester.ap_id, 'content' => '<p>quoting</p>',
      'published' => Time.current.iso8601, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
      'quote' => quoted.ap_id }
  end
  let(:request) do
    { 'id' => "#{requester.ap_id}/quote_requests/1", 'type' => 'QuoteRequest',
      'actor' => requester.ap_id, 'object' => quoted.ap_id, 'instrument' => quoting_note }
  end

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity) { |**args| sent << args and { success: true, code: 202 } }
    allow(ActivityPubHttpClient).to receive(:fetch_verified).with(quoting_uri, signing_actor: owner).and_return(nil)
  end

  it 'answers with the quoting post embedded in the request when that post cannot be fetched' do
    perform_enqueued_jobs(only: described_class) { described_class.perform_later_for(request, requester) }

    expect(sent.first[:activity]).to include('type' => 'Accept')
    expect(sent.first[:activity]['object']).to include('id' => request['id'], 'instrument' => quoting_uri)
    expect(ActivityPubObject.find_by(ap_id: quoting_uri).actor).to eq(requester)
  end
end
