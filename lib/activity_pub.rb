# frozen_string_literal: true

module ActivityPub
  # ActivityPub基底例外
  class Error < StandardError; end

  # バリデーションエラー
  class ValidationError < Error; end

  # HTTP署名エラー
  class SignatureError < Error; end

  # アクター取得エラー
  class ActorFetchError < Error; end
end
