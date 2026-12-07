# frozen_string_literal: true

module ActivityPub
  # ActivityPub基底例外
  class Error < StandardError; end

  # バリデーションエラー
  class ValidationError < Error; end

  # HTTP署名エラー
  class SignatureError < Error; end

  # 旧draft形式のSignatureヘッダに、同じパラメータが2回以上ある(文言はMastodonと同じ)
  class DuplicateSignatureParameterError < SignatureError
    def initialize(message = 'Error parsing signature with duplicate keys')
      super
    end
  end

  # アクター取得エラー
  class ActorFetchError < Error; end
end
