# frozen_string_literal: true

class LinkPreview < ApplicationRecord
  validates :url, presence: true, uniqueness: true
  validates :title, length: { maximum: 255 }
  validates :description, length: { maximum: 500 }

  scope :recent, -> { order(created_at: :desc) }

  # 取り直すまでの期間
  REFRESH_INTERVAL = 1.week
  # 取得できなかったURL(題名の無い記録)を、次に取りに行くまでの期間
  FAILED_RETRY_INTERVAL = 1.day

  # 表示に使うプレビュー。保存してあるものをそのまま返し、リンク先へは取りに行かない。
  # 記録が無いか古ければ、取得をジョブに任せる(次の表示から反映される)
  def self.for_display(url)
    return nil if url.blank?

    preview = find_by(url: url)
    LinkPreviewScheduler.refresh_later(url) unless preview&.fresh?
    preview
  end

  # リンク先からOGP情報を取得して保存する(ジョブから呼ぶ)。
  # 取得できなかったときも、取りに行った時刻を記録する。前の内容があればそれを残し、
  # 無ければ内容の無い記録を作る(題名が無い記録は表示されない)
  def self.fetch_or_create(url)
    return nil if url.blank?

    existing = find_by(url: url)
    return existing if existing&.fresh?

    ogp_data = OgpFetcher.fetch(url)
    return record_failed_fetch(existing, url) unless ogp_data

    if existing
      existing.update!(ogp_data)
      # 内容が前と同じでも、取り直した時刻を進める
      existing.touch unless existing.saved_changes?
      existing
    else
      create!(ogp_data)
    end
  rescue StandardError => e
    Rails.logger.warn "Failed to create link preview for #{url}: #{e.message}"
    nil
  end

  def self.record_failed_fetch(existing, url)
    if existing
      existing.touch
    else
      create!(url: url)
    end
    nil
  end
  private_class_method :record_failed_fetch

  # 取り直さなくてよい間は true。題名の無い記録(取得できなかったURL)は、短い期間で取り直す
  def fresh?
    updated_at > (title.blank? ? FAILED_RETRY_INTERVAL : REFRESH_INTERVAL).ago
  end
end
