# frozen_string_literal: true

class ScheduledStatus < ApplicationRecord
  belongs_to :actor
  has_many_attached :media_attachments

  # 予約できるのは、これより先の時刻(Mastodonと同じ)。定期の確認(ScheduledStatusesSchedulerJob)は、
  # ここまでに公開の時刻が来る予約を拾う
  MINIMUM_OFFSET = 5.minutes

  validates :scheduled_at, presence: true
  validates :params, presence: true
  validate :validate_scheduled_time
  validate :validate_params_format
  validate :validate_media_attachments, if: :will_save_change_to_media_attachment_ids?

  scope :due, -> { where(scheduled_at: ..Time.current) }
  scope :pending, -> { where('scheduled_at > ?', Time.current) }
  scope :for_actor, ->(actor) { where(actor: actor) }

  # 公開の時刻が来ている予約をすべて公開する。[公開した件数, 公開できなかった件数] を返す
  def self.publish_due!
    published = 0
    failed = 0

    due.find_each do |scheduled_status|
      scheduled_status.publish! ? published += 1 : failed += 1
    rescue StandardError => e
      Rails.logger.error "Failed to publish scheduled status #{scheduled_status.id}: #{e.message}"
      failed += 1
    end

    [published, failed]
  end

  # 公開して、作った投稿を返す。ほかの実行が先に公開していたときと、保存できない内容で
  # 予約を捨てたときは nil を返す。一時的な失敗は例外のまま上げる
  def publish!
    PublishScheduledStatusOrganizer.call(self).status
  end

  def due?
    scheduled_at <= Time.current
  end

  def pending?
    scheduled_at > Time.current
  end

  # 添付(media_attachments)は、投稿と同じ形にするため ScheduledStatusSerializer が足す
  def to_mastodon_api
    {
      id: id.to_s,
      scheduled_at: scheduled_at.iso8601,
      params: serialize_params
    }
  end

  private

  def validate_scheduled_time
    return unless scheduled_at
    return unless scheduled_at < MINIMUM_OFFSET.from_now

    errors.add(:scheduled_at, 'must be at least 5 minutes from now')
  end

  def validate_params_format
    return unless params

    unless params.is_a?(Hash)
      errors.add(:params, 'must be a hash')
      return
    end

    # 添付があれば、本文は無くてもよい(Mastodonと同じ)
    errors.add(:params, 'must include status text') if params['status'].blank? && !own_media?
    errors.add(:params, 'status text too long (maximum 9999 characters)') if params['status'].to_s.length > 9999
    validate_poll_options
  end

  def own_media?
    media_ids = Array(media_attachment_ids)
    media_ids.any? && actor.present? && actor.media_attachments.exists?(id: media_ids)
  end

  # 載せる添付は、予約するときに、投稿するときと同じ規則で確かめる(Mastodonも予約の前に
  # PostStatusService#validate_media!で確かめる)。公開するときにも、もう一度確かめる
  def validate_media_attachments
    MediaAttachment.for_new_status!(actor, media_attachment_ids) if actor
  rescue MediaAttachment::Unattachable => e
    errors.add(:base, e.message)
  end

  # 公開のときに作れない投票は、予約のときに断る(Mastodonの PostStatusService#schedule_status! も、
  # 予約する前に投票を検証する)。締切の指定が無い(0の)投票は、公開のときに1日になるので受け付ける
  def validate_poll_options
    poll = params['poll']
    return if poll.blank?

    poll = {} unless poll.is_a?(Hash)
    options = Array(poll['options']).compact_blank
    errors.add(:params, "poll must have between 2 and #{Poll::MAX_OPTIONS} options") unless options.length.between?(2, Poll::MAX_OPTIONS)

    expires_in = poll['expires_in'].to_i
    return if expires_in.zero? || expires_in.between?(Poll::MIN_EXPIRATION.to_i, Poll::MAX_EXPIRATION.to_i)

    errors.add(:params, 'poll expiry must be between 5 minutes and 1 month')
  end

  def serialize_params
    base_params = params.except('poll').merge(
      poll: params['poll'] ? serialize_poll_params : nil
    ).compact

    # statusフィールドが存在する場合、textフィールドとしても提供
    base_params['text'] = base_params['status'] if base_params['status'].present?

    # visibilityフィールドが必須のため、デフォルト値を確保
    base_params['visibility'] ||= 'public'

    base_params
  end

  def serialize_poll_params
    poll_params = params['poll']
    return nil unless poll_params

    {
      options: poll_params['options'],
      expires_in: poll_params['expires_in'],
      multiple: poll_params['multiple'] || false,
      hide_totals: poll_params['hide_totals'] || false
    }
  end
end
