# frozen_string_literal: true

# 保存先(R2かローカル)による違いを1か所にまとめる。blobの作り方と、添付の公開URLの組み立て
module BlobStorage
  extend ActiveSupport::Concern

  def self.s3_enabled?
    ENV['S3_ENABLED'] == 'true'
  end

  # R2のカスタムドメインから配るときのURL。カスタムドメインを使わない設定ならnil
  def self.cdn_url(key)
    return nil unless s3_enabled? && ENV['S3_ALIAS_HOST'].present?

    "https://#{ENV.fetch('S3_ALIAS_HOST', nil)}/#{key}"
  end

  # 添付の公開URL。添付が無ければnil
  def self.public_url(attached)
    return nil unless attached.attached?

    cdn_url(attached.blob.key) || Rails.application.routes.url_helpers.url_for(attached)
  end

  private

  # S3有効時はカスタムキー付きでR2にアップロード、無効時はローカルストレージ
  # @param io [IO] アップロードするファイルのIO
  # @param filename [String] ファイル名
  # @param content_type [String] Content-Type
  # @param folder [String] S3上のフォルダプレフィックス (例: "img", "avatar", "cache")
  # @return [ActiveStorage::Blob]
  def create_storage_blob(io:, filename:, content_type:, folder:, metadata: {})
    if BlobStorage.s3_enabled?
      custom_key = "#{folder}/#{SecureRandom.hex(16)}"
      ActiveStorage::Blob.create_and_upload!(
        io: io,
        filename: filename,
        content_type: content_type,
        service_name: :cloudflare_r2,
        key: custom_key,
        metadata: metadata
      )
    else
      ActiveStorage::Blob.create_and_upload!(
        io: io,
        filename: filename,
        content_type: content_type,
        metadata: metadata
      )
    end
  end
end
