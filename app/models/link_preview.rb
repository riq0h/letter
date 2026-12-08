# frozen_string_literal: true

class LinkPreview < ApplicationRecord
  # カードの作者のアカウント(ページの fediverse:creator が名乗り、そのアカウントがページのドメインを載せているもの)と、
  # 名乗られたこのサーバのアカウントでドメインを載せていないもの(Mastodonの PreviewCard の author_account・
  # unverified_author_account)。どちらも LinkPreviewAuthorResolver が決める
  belongs_to :author_actor, class_name: 'Actor', optional: true, inverse_of: :authored_link_previews
  belongs_to :unverified_author_actor, class_name: 'Actor', optional: true, inverse_of: :unverified_authored_link_previews

  validates :url, presence: true, uniqueness: true
  validates :title, length: { maximum: 255 }
  validates :description, length: { maximum: 500 }

  scope :recent, -> { order(created_at: :desc) }

  # 取り直すまでの期間
  REFRESH_INTERVAL = 1.week
  # 取得できなかったURL(題名の無い記録)を、次に取りに行くまでの期間
  FAILED_RETRY_INTERVAL = 1.day
  # 表示に使ったことを last_used_at に記録する間隔。保持期間(link_preview_retention_days)の下限より短くする
  USED_MARK_INTERVAL = 7.days

  # time より後に取得も表示もされていないプレビュー(RetentionCleanupJob が消す対象)。
  # updated_at は最後に取りに行った時刻、last_used_at は最後に表示に使った時刻(記録が無ければ NULL)
  scope :unused_since, ->(time) { where(updated_at: ...time).where('last_used_at IS NULL OR last_used_at < ?', time) }

  # 表示に使うプレビュー。保存してあるものをそのまま返し、リンク先へは取りに行かない。
  # 記録が無いか古ければ、取得をジョブに任せる(次の表示から反映される)。
  # 取得のジョブは、取得できてもできなくても updated_at を進めるので、ここで表示したプレビューは
  # RetentionCleanupJob の対象にならない
  def self.for_display(url)
    return nil if url.blank?

    preview = find_by(url: url)
    LinkPreviewScheduler.refresh_later(url) unless preview&.fresh?
    preview
  end

  # 表示に使った時刻を last_used_at に記録する(取り直しを予約しないAPIの表示から呼ぶ)。
  # updated_at(最後に取りに行った時刻)は動かさないので、取り直しの時期(fresh?)は変わらない。
  # 書き込みを増やさないよう、記録するのは、取得からも前の記録からも間隔を過ぎたものだけ
  def self.mark_used(previews)
    threshold = USED_MARK_INTERVAL.ago
    stale_ids = Array(previews).compact.select { |preview| preview.last_active_at < threshold }.map(&:id)
    return if stale_ids.empty?

    where(id: stale_ids).update_all(last_used_at: Time.current)
  rescue StandardError => e
    Rails.logger.warn "Failed to mark link previews as used: #{e.message}"
  end

  # リンク先からOGP情報を取得して保存する(ジョブから呼ぶ)。
  # 取得できなかったときも、取りに行った時刻を記録する。前の内容があればそれを残し、
  # 無ければ内容の無い記録を作る(題名が無い記録は表示されない)。
  # 作者のアカウントは、取得できるたびに決め直す(ページから消えたり、ドメインが載らなくなったりしたら外れる)。
  # force のときは、取り直す時期(fresh?)の前でも取りに行く
  def self.fetch_or_create(url, force: false)
    return nil if url.blank?

    existing = find_by(url: url)
    return existing if existing&.fresh? && !force

    ogp_data = OgpFetcher.fetch(url)
    return record_failed_fetch(existing, url) unless ogp_data

    creator, page_host = ogp_data.values_at(:creator, :page_host)
    ogp_data = ogp_data.except(:creator, :page_host).merge(LinkPreviewAuthorResolver.call(creator, page_host))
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

  # 最後に取得したか、表示に使った時刻
  def last_active_at
    [updated_at, last_used_at].compact.max
  end
end
