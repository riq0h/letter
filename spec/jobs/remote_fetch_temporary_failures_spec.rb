# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿や承認の証明を取りに行くジョブは、相手のサーバが一時的に応答しない(接続できない・5xx)ときは
# 間を置いて取り直す。「無い」という答え(404・410)では取り直さない
RSpec.describe 'Jobs that fetch from other servers when the server is temporarily down' do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  let!(:local_actor) { create(:actor) }
  let(:author) { create(:actor, :remote, domain: 'origin.example', ap_id: 'https://origin.example/users/alice') }

  before { allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34']) }

  def origin_answers(code)
    response = OutboundHttp::Response.new(code: code, headers: { 'content-type' => 'application/activity+json' },
                                          body: '{}')
    allow(OutboundHttp).to receive(:get).and_return(response)
  end

  def origin_does_not_answer
    allow(OutboundHttp).to receive(:get).and_raise(Net::OpenTimeout, 'execution expired')
  end

  describe FetchForwardedObjectJob do
    let(:object_uri) { 'https://origin.example/notes/1' }

    it 'fetches a forwarded post again later when its origin does not answer' do
      origin_does_not_answer

      expect { described_class.perform_now(object_uri, author.ap_id) }
        .to have_enqueued_job(described_class).with(object_uri, author.ap_id)
    end

    it 'fetches again later when the origin answers with a server error' do
      origin_answers(503)

      expect { described_class.perform_now(object_uri, author.ap_id) }.to have_enqueued_job(described_class)
    end

    it 'does not fetch again when the origin says the post is gone' do
      origin_answers(410)

      expect { described_class.perform_now(object_uri, author.ap_id) }.not_to have_enqueued_job(described_class)
    end
  end

  describe ProcessQuoteRequestAnswerJob do
    let(:quoted) { create(:activity_pub_object, :remote, actor: author) }
    let(:my_post) { create(:activity_pub_object, actor: local_actor) }
    let(:quote_post) { QuotePost.create!(actor: local_actor, object: my_post, quoted_object: quoted, ap_id: "#{my_post.ap_id}#quote") }
    let(:authorization_uri) { 'https://origin.example/users/alice/quote_authorizations/1' }

    it 'verifies an approval again later when the server of the author does not answer' do
      origin_does_not_answer

      expect { described_class.perform_now(quote_post.id, 'Accept', author.id, authorization_uri) }
        .to have_enqueued_job(described_class).with(quote_post.id, 'Accept', author.id, authorization_uri)

      expect(quote_post.reload).not_to be_approved
    end
  end

  describe ReblogFetchJob do
    let(:boost) { { 'id' => 'https://origin.example/users/alice/statuses/9/activity', 'object' => 'https://other.example/notes/2' } }

    it 'fetches a boosted post again later when its server does not answer' do
      origin_does_not_answer

      expect { described_class.perform_now(boost, author.id) }.to have_enqueued_job(described_class).with(boost, author.id)
    end
  end
end
