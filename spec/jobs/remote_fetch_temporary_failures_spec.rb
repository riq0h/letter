# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿や承認の証明を取りに行くジョブは、相手のサーバが一時的に応答しない(接続できない・5xx)ときは
# 間を広げながら取り直す(Mastodonと同じ回数、2倍の間隔)。「無い」という答え(404・410)や、
# 受け付けないという答え(501)では取り直さない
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

    it 'does not fetch again when the origin says it does not serve such requests' do
      origin_answers(501)

      expect { described_class.perform_now(object_uri, author.ap_id) }.not_to have_enqueued_job(described_class)
    end

    it 'fetches again later when the origin could not check the signature yet' do
      origin_answers(401)

      expect { described_class.perform_now(object_uri, author.ap_id) }.to have_enqueued_job(described_class)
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

    # Mastodonは受信した活動の処理を8回やり直す
    it 'fetches 9 times in all before giving up' do
      origin_does_not_answer

      perform_enqueued_jobs { described_class.perform_later(boost, author.id) }

      expect(OutboundHttp).to have_received(:get).exactly(9).times
    end
  end

  describe FetchQuotedObjectJob do
    let(:status) { create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/5') }
    let(:quoted_uri) { 'https://other.example/notes/6' }

    it 'fetches the quoted post again later when its server does not answer' do
      origin_does_not_answer

      expect { described_class.perform_now(status.id, quoted_uri) }
        .to have_enqueued_job(described_class).with(status.id, quoted_uri)
    end

    it 'does not fetch again when the quoted post is gone' do
      origin_answers(404)

      expect { described_class.perform_now(status.id, quoted_uri) }.not_to have_enqueued_job(described_class)
    end
  end

  describe ResolveMentionJob do
    let(:status) { create(:activity_pub_object, :remote, actor: author, ap_id: 'https://origin.example/notes/7') }
    let(:mentioned_uri) { 'https://other.example/users/carol' }

    it 'fetches the mentioned account again later when its server does not answer' do
      origin_does_not_answer

      expect { described_class.perform_now(status.id, mentioned_uri) }
        .to have_enqueued_job(described_class).with(status.id, mentioned_uri)
    end

    it 'does not fetch again when the account is gone' do
      origin_answers(410)

      expect { described_class.perform_now(status.id, mentioned_uri) }.not_to have_enqueued_job(described_class)
    end
  end

  describe RemoteMediaDownloadJob do
    let(:media) { create(:media_attachment, remote_url: 'https://origin.example/media/photo.png') }

    it 'downloads again later when the server does not answer' do
      origin_does_not_answer

      expect { described_class.perform_now(media.id) }.to have_enqueued_job(described_class).with(media.id)
    end

    it 'downloads again later when the server answers with a server error' do
      origin_answers(503)

      expect { described_class.perform_now(media.id) }.to have_enqueued_job(described_class).with(media.id)
    end

    it 'does not download again when the file is gone' do
      origin_answers(404)

      expect { described_class.perform_now(media.id) }.not_to have_enqueued_job(described_class)
    end

    it 'does not download again a file over the size limit' do
      allow(OutboundHttp).to receive(:get).and_raise(OutboundHttp::BodyTooLargeError, 'Body size exceeds limit')

      expect { described_class.perform_now(media.id) }.not_to have_enqueued_job(described_class)
    end
  end
end
