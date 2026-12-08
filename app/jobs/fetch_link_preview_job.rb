# frozen_string_literal: true

require 'net/http'
require 'timeout'

# URLからOGP情報を取得してリンクプレビューカードを生成するジョブ
class FetchLinkPreviewJob < ApplicationJob
  queue_as :pull

  # リトライ設定: ネットワークエラーのみ再試行
  retry_on Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED, wait: :polynomially_longer, attempts: 3

  # force: 取り直す時期の前でも取りに行く(作者のアカウントを決め直すとき。ActorProfileSettings)
  def perform(url, activity_pub_object_id = nil, force: false)
    Rails.logger.info "🔗 Fetching link preview for: #{url}"

    return unless valid_url?(url)

    # 既存のプレビューがあるかチェック
    existing_preview = LinkPreview.find_by(url: url)
    if existing_preview&.fresh? && !force
      Rails.logger.debug { "✅ Fresh link preview already exists for: #{url}" }
      return existing_preview
    end

    # リンクプレビューを取得または作成
    preview = LinkPreview.fetch_or_create(url, force: force)

    if preview
      Rails.logger.info "✅ Link preview created/updated for: #{url}"

      # 関連するActivityPubObjectの処理完了ログ
      if activity_pub_object_id
        object = ActivityPubObject.find_by(id: activity_pub_object_id)
        Rails.logger.debug { "✅ Link preview processed for object #{object.id}" } if object
      end

      preview
    else
      Rails.logger.warn "⚠️  Failed to create link preview for: #{url}"
      nil
    end
  rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED => e
    raise e # ネットワークエラーはretry_onに委譲
  rescue StandardError => e
    Rails.logger.error "Link preview fetch failed for #{url}: #{e.message}"
    nil
  end

  private

  def valid_url?(url)
    return false if url.blank?

    # 基本的なURL形式チェック。内部のアドレスかどうかは、取得するとき(OgpFetcher)に
    # 転送先も含めて SsrfProtection で確かめる
    uri = URI.parse(url)
    %w[http https].include?(uri.scheme)
  rescue URI::InvalidURIError
    Rails.logger.warn "⚠️  Invalid URL format: #{url}"
    false
  end
end
