# frozen_string_literal: true

require 'rails_helper'

# 署名のヘッダに同じパラメータ・同じラベルが重なっている配送。旧draft形式は断り(Mastodonと同じ)、
# RFC 9421 は Mastodon(linzer)と同じ読み方をする。どちらも、だれの鍵で確かめるかと検証とで同じ値を使う
RSpec.describe 'Signatures that repeat a parameter', type: :request do
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:sender_and_key) { remote_actor_with_key(username: 'mika', domain: 'friend.example', ap_id: 'https://friend.example/users/mika') }
  let(:sender) { sender_and_key.first }
  let(:key) { sender_and_key.last }
  let!(:other) { create(:actor, :remote, username: 'ren', domain: 'other.example', ap_id: 'https://other.example/users/ren') }
  let(:body) do
    { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => 'https://friend.example/notes/1/activity', 'type' => 'Create',
      'actor' => sender.ap_id, 'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'cc' => [owner.ap_id],
      'object' => { 'id' => 'https://friend.example/notes/1', 'type' => 'Note', 'attributedTo' => sender.ap_id,
                    'content' => '<p>Good morning</p>', 'published' => Time.now.utc.iso8601,
                    'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'cc' => [owner.ap_id] } }.to_json
  end

  def stored_note
    ActivityPubObject.find_by(ap_id: 'https://friend.example/notes/1')
  end

  describe 'in the draft-cavage Signature header' do
    # 正しく署名した配送のSignatureヘッダを、ブロックが返す値に差し替えて届ける
    def deliver_with_signature
      headers = cavage_headers(path: '/inbox', body: body, actor: sender, key: key)
      headers['Signature'] = yield(headers['Signature'])
      post '/inbox', params: body, headers: headers
    end

    it 'refuses a second keyId, with the answer Mastodon gives' do
      deliver_with_signature { |signature| %(#{signature},keyId="#{other.ap_id}#main-key") }

      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to eq('error' => 'Error parsing signature with duplicate keys')
      expect(stored_note).to be_nil
    end

    it 'refuses a keyId put in front of the real one' do
      deliver_with_signature { |signature| %(keyId="#{other.ap_id}#main-key",#{signature}) }

      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to eq('error' => 'Error parsing signature with duplicate keys')
      expect(stored_note).to be_nil
    end

    it 'refuses any other repeated parameter, quoted or not' do
      ['algorithm="rsa-sha256"', 'algorithm=hs2019', 'headers="date"', 'signature="AAAA"'].each do |repeated|
        deliver_with_signature { |signature| "#{signature},#{repeated}" }

        expect(response).to have_http_status(:unauthorized), "accepted a repeated #{repeated}"
        expect(response.parsed_body).to eq('error' => 'Error parsing signature with duplicate keys')
      end
      deliver_with_signature { |signature| "#{signature},created=1,created=2" }

      expect(response).to have_http_status(:unauthorized)
      expect(stored_note).to be_nil
    end

    it 'still takes in a signature that gives created and expires once, without quotes' do
      deliver_with_signature { |signature| "#{signature},created=#{Time.now.to_i},expires=#{5.minutes.from_now.to_i}" }

      expect(response).to have_http_status(:accepted)
      expect(stored_note).to be_present
    end
  end

  describe 'in the RFC 9421 Signature-Input header' do
    let(:components) { '("@method" "@target-uri" "content-digest")' }
    let(:created) { Time.now.to_i }
    let(:sender_key_id) { %(keyid="#{sender.ap_id}#main-key") }
    let(:other_key_id) { %(keyid="#{other.ap_id}#main-key") }

    # sent: Signature-Input ヘッダの値。signed: 送り手が署名ベースの "@signature-params" の行に使った値。
    # covered: 署名ベースに並べるコンポーネント。ブロックを渡すと、署名(Base64)から Signature ヘッダの値を作る
    def deliver_rfc9421(sent:, signed:, covered: %w[@method @target-uri content-digest])
      digest = "sha-256=:#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(body))}:"
      values = { '@method' => 'POST', '@target-uri' => "#{Rails.application.config.activitypub.base_url}/inbox",
                 'content-digest' => digest }
      base = (covered.map { |name| %("#{name}": #{values.fetch(name)}) } + [%("@signature-params": #{signed})]).join("\n")
      signature = Base64.strict_encode64(key.sign(OpenSSL::Digest.new('SHA256'), base))

      post '/inbox', params: body, headers: { 'Content-Type' => 'application/activity+json', 'Content-Digest' => digest,
                                              'Signature-Input' => sent,
                                              'Signature' => block_given? ? yield(signature) : "sig1=:#{signature}:" }
    end

    it 'takes the last of a repeated keyid as the signer, and checks the signature over the merged parameters' do
      deliver_rfc9421(sent: "sig1=#{components};created=#{created};#{other_key_id};#{sender_key_id}",
                      signed: "#{components};created=#{created};#{sender_key_id}")

      expect(response).to have_http_status(:accepted)
      expect(stored_note).to have_attributes(actor: sender)
    end

    it 'refuses a signature made over the repeated parameters as they were written' do
      repeated = "#{components};created=#{created};#{sender_key_id};#{sender_key_id}"

      deliver_rfc9421(sent: "sig1=#{repeated}", signed: repeated)

      expect(response).to have_http_status(:unauthorized)
      expect(stored_note).to be_nil
    end

    it 'does not take the first of a repeated keyid as the signer' do
      deliver_rfc9421(sent: "sig1=#{components};created=#{created};#{sender_key_id};#{other_key_id}",
                      signed: "#{components};created=#{created};#{sender_key_id}")

      expect(response).to have_http_status(:unauthorized)
      expect(stored_note).to be_nil
    end

    it 'uses the last definition when a label is repeated' do
      definition = "#{components};created=#{created};#{sender_key_id}"

      deliver_rfc9421(sent: "sig1=#{components};created=#{created};#{other_key_id}, sig1=#{definition}", signed: definition)

      expect(response).to have_http_status(:accepted)
      expect(stored_note).to have_attributes(actor: sender)
    end

    it 'refuses a Signature-Input that carries two different labels' do
      definition = "#{components};created=#{created};#{sender_key_id}"

      deliver_rfc9421(sent: "sig1=#{definition}, sig2=#{components};created=#{created};#{other_key_id}", signed: definition)

      expect(response).to have_http_status(:unauthorized)
      expect(stored_note).to be_nil
    end

    it 'refuses a signature that covers the same component twice, as Mastodon does' do
      repeated = %(("@method" "@method" "@target-uri" "content-digest");created=#{created};#{sender_key_id})

      deliver_rfc9421(sent: "sig1=#{repeated}", signed: repeated, covered: %w[@method @method @target-uri content-digest])

      expect(response).to have_http_status(:unauthorized)
      expect(stored_note).to be_nil
    end

    it 'checks a signature with repeated parameters over the merged parameters written the standard way' do
      deliver_rfc9421(sent: "sig1=( \"@method\"  \"@target-uri\" \"content-digest\");created=00#{created};#{other_key_id};#{sender_key_id}",
                      signed: "#{components};created=#{created};#{sender_key_id}")

      expect(response).to have_http_status(:accepted)
      expect(stored_note).to have_attributes(actor: sender)
    end

    it 'takes the signature of the label itself, not of a label that ends with it' do
      definition = "#{components};created=#{created};#{sender_key_id}"

      deliver_rfc9421(sent: "sig1=#{definition}", signed: definition) do |signature|
        "xsig1=:#{Base64.strict_encode64('not a signature')}:, sig1=:#{signature}:"
      end

      expect(response).to have_http_status(:accepted)
      expect(stored_note).to have_attributes(actor: sender)
    end

    it 'still takes in a signature whose parameters appear once' do
      definition = "#{components};created=#{created};#{sender_key_id};alg=\"rsa-v1_5-sha256\""

      deliver_rfc9421(sent: "sig1=#{definition}", signed: definition)

      expect(response).to have_http_status(:accepted)
      expect(stored_note).to have_attributes(actor: sender)
    end
  end
end
