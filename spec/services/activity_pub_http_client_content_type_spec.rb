# frozen_string_literal: true

require 'rails_helper'

# ActivityPubのContent-Typeで返された文書だけを取り込む(利用者がJSONを置けるホストからの、名義のかたりを防ぐ)
RSpec.describe ActivityPubHttpClient do
  let(:client) { described_class.new }
  let(:uri) { 'https://origin.example/users/alice' }

  def response(content_type)
    instance_double(OutboundHttp::Response, code: 200, success?: true, headers: { 'content-type' => content_type },
                                            body: { 'id' => uri, 'type' => 'Person' }.to_json)
  end

  before { allow(client).to receive(:validate_url_for_ssrf!).and_return(true) }

  it 'takes a document served as application/activity+json' do
    allow(OutboundHttp).to receive(:get).and_return(response('application/activity+json; charset=utf-8'))

    expect(client.fetch_object(uri)).to include('id' => uri)
  end

  it 'takes a document served as application/ld+json with the ActivityStreams profile' do
    allow(OutboundHttp).to receive(:get)
      .and_return(response('application/ld+json; profile="https://www.w3.org/ns/activitystreams"'))

    expect(client.fetch_object(uri)).to include('id' => uri)
  end

  it 'refuses a document served as plain JSON or text' do
    %w[application/json text/plain].each do |content_type|
      allow(OutboundHttp).to receive(:get).and_return(response(content_type))

      expect(client.fetch_object(uri)).to be_nil
    end
  end

  it 'refuses a plain JSON document fetched with a signature too' do
    allow(OutboundHttp).to receive(:get).and_return(response('application/json'))
    signer = create(:actor, username: 'owner', local: true)

    expect(client.fetch_object(uri, signing_actor: signer)).to be_nil
  end
end
