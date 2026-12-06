# frozen_string_literal: true

# プッシュ通知(Web Push)のVAPID鍵。環境変数かcredentialsに、PEMをBase64にした形で置く。
# APIの応答に載せる公開鍵と、送信の署名に使う鍵を、ここから読む
module VapidKey
  class << self
    # PEMの公開鍵・秘密鍵。設定が無ければnil
    def public_pem
      decode(ENV['VAPID_PUBLIC_KEY'] || Rails.application.credentials.dig(:vapid, :public_key))
    end

    def private_pem
      decode(ENV['VAPID_PRIVATE_KEY'] || Rails.application.credentials.dig(:vapid, :private_key))
    end

    # クライアントへ渡す公開鍵(圧縮していない点をURL向けのBase64にしたもの)。
    # 設定が無いか、PEMとして読めなければnil。読んだ結果は設定の値ごとに覚えておく
    def public_key
      pem = public_pem
      return nil if pem.blank?

      @public_keys ||= {}
      @public_keys.fetch(pem) { @public_keys[pem] = encode_public_key(pem) }
    end

    private

    def decode(raw_key)
      raw_key.present? ? Base64.decode64(raw_key) : nil
    end

    def encode_public_key(pem)
      point = OpenSSL::PKey::EC.new(pem).public_key.to_bn.to_s(2)
      Base64.urlsafe_encode64(point, padding: false)
    rescue OpenSSL::PKey::PKeyError, ArgumentError => e
      Rails.logger.error "VAPID public key is not a Base64-encoded PEM: #{e.message}"
      nil
    end
  end
end
