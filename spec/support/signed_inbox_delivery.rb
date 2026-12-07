# frozen_string_literal: true

# 他サーバからの配送を、本物の署名を付けてinboxへ届ける(request spec用)。
# 署名はここで独自に組み立てるので、受信側の検証(HttpSignatureVerifier)を差し替えずに通せる
module SignedInboxDelivery
  ACTIVITY_CONTENT_TYPE = 'application/activity+json'

  # 鍵を持つ他サーバのアカウントと、その秘密鍵
  def remote_actor_with_key(**attributes)
    key = OpenSSL::PKey::RSA.new(2048)
    [create(:actor, :remote, public_key: key.public_key.to_pem, **attributes), key]
  end

  # draft-cavage形式(Mastodonが先に試す形式・多くのサーバ)の署名を付けたヘッダー。
  # overrides の sign_path・sign_body を変えると、送るものと署名したものが食い違うリクエストを作れる。date は署名の時刻
  def cavage_headers(path:, body:, actor:, key:, **overrides)
    overrides.assert_valid_keys(:date, :sign_path, :sign_body)
    date = overrides.fetch(:date) { Time.now.utc }
    sign_path = overrides.fetch(:sign_path, path)
    digest = "SHA-256=#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(overrides.fetch(:sign_body, body)))}"
    signed = { '(request-target)' => "post #{sign_path}", 'host' => host, 'date' => date.httpdate,
               'digest' => digest, 'content-type' => ACTIVITY_CONTENT_TYPE }
    signature = key.sign(OpenSSL::Digest.new('SHA256'), signed.map { |name, value| "#{name}: #{value}" }.join("\n"))

    { 'Host' => host, 'Date' => signed['date'], 'Digest' => digest, 'Content-Type' => ACTIVITY_CONTENT_TYPE,
      'Signature' => %(keyId="#{actor.ap_id}#main-key",algorithm="rsa-sha256",headers="#{signed.keys.join(' ')}",) +
        %(signature="#{Base64.strict_encode64(signature)}") }
  end

  # RFC 9421形式(Mastodon 4.7以降が、draft-cavage形式に400か401が返ったときに送り直す形式)の署名を付けたヘッダー
  def rfc9421_headers(path:, body:, actor:, key:, created: Time.now.to_i)
    digest = "sha-256=:#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(body))}:"
    params = %(("@method" "@target-uri" "content-digest");created=#{created};keyid="#{actor.ap_id}#main-key";alg="rsa-v1_5-sha256")
    base = [%("@method": POST), %("@target-uri": #{Rails.application.config.activitypub.base_url}#{path}),
            %("content-digest": #{digest}), %("@signature-params": #{params})].join("\n")
    signature = Base64.strict_encode64(key.sign(OpenSSL::Digest.new('SHA256'), base))

    { 'Content-Type' => ACTIVITY_CONTENT_TYPE, 'Content-Digest' => digest,
      'Signature-Input' => "sig1=#{params}", 'Signature' => "sig1=:#{signature}:" }
  end

  def deliver_signed(activity, from:, key:, to: '/inbox', **)
    body = activity.to_json
    post to, params: body, headers: cavage_headers(path: to, body: body, actor: from, key: key, **)
  end
end

RSpec.configure do |config|
  config.include SignedInboxDelivery, type: :request
end
