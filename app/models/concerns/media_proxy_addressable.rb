# frozen_string_literal: true

# /media_proxy のURLに入れる識別子。
# 公開・未収載の投稿のメディアは、IDをそのまま使う。
# フォロワー限定・ダイレクトの投稿のメディアは、IDに署名を付け、IDを順にたどっても届かないようにする。
# ブラウザやクライアントは画像の取得に認証情報を付けないので、URLそのものを推測できないものにしている
module MediaProxyAddressable
  extend ActiveSupport::Concern

  PROXY_PARAM_FORMAT = /\A(?<id>\d+)(?:-(?<token>[0-9a-f]+))?\z/
  PROXY_TOKEN_LENGTH = 32

  class_methods do
    # 署名は secret_key_base から導いた鍵で作る。鍵を替えると、署名付きのURLはすべて変わる
    def proxy_token(id)
      OpenSSL::HMAC.hexdigest('SHA256', proxy_token_key, id.to_s).first(PROXY_TOKEN_LENGTH)
    end

    # /media_proxy/:id の :id から、中継してよいメディアを引く。
    # 署名が付いていれば署名を確かめ、付いていなければ公開・未収載の投稿のメディアだけを返す
    def for_proxy_param(param)
      matched = PROXY_PARAM_FORMAT.match(param.to_s)
      return nil unless matched

      media = find_by(id: matched[:id])
      return nil unless media

      if matched[:token]
        media if ActiveSupport::SecurityUtils.secure_compare(matched[:token], proxy_token(media.id))
      else
        media unless media.proxy_token_required?
      end
    end

    private

    def proxy_token_key
      @proxy_token_key ||= Rails.application.key_generator.generate_key('media_proxy', 32)
    end
  end

  # 投稿に付いていないメディアと、公開・未収載でない投稿のメディアは、署名付きのURLでしか中継しない
  def proxy_token_required?
    !object&.publicly_accessible?
  end

  def proxy_param
    proxy_token_required? ? "#{id}-#{self.class.proxy_token(id)}" : id.to_s
  end
end
