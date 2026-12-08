# frozen_string_literal: true

# 配送に失敗し続けているサーバの記録。Mastodonの配送失敗の扱い(DeliveryFailureTracker)に合わせ、
# 配送に失敗した日を数え、その日数が一定に達したサーバへの配送だけを止める。配送か受信に成功すれば
# 記録を消して再開する。配送を止めてもフォロー関係は消さない
class UnavailableServer < ApplicationRecord
  # 配送に失敗した日がこの日数に達した(その間に1度も成功していない)サーバへは配送しない。
  # Mastodonは7日(DeliveryFailureTracker::FAILURE_THRESHOLDS)。その2倍の余裕を持たせる。
  # 失敗が続いた期間ではなく失敗した日を数えるので、たまにしか送らない相手のサーバも、
  # 送るたびに失敗していれば止まる。日はMastodonと同じくUTCで区切る
  FAILURE_DAYS_THRESHOLD = 14

  # 4xxのうち、Mastodonが再送の対象とする(=相手側の一時的な問題とみなす)もの
  RETRYABLE_CLIENT_ERRORS = [401, 408, 429].freeze

  validates :domain, presence: true, uniqueness: true
  validates :reason, inclusion: { in: %w[gone timeout error] }
  validates :first_error_at, :last_error_at, presence: true

  before_validation :normalize_domain

  # ドメインへの配送を止めているか
  def self.unavailable?(domain)
    find_by(domain: normalize_domain_name(domain))&.unavailable? || false
  end

  def unavailable?
    failure_days >= FAILURE_DAYS_THRESHOLD
  end

  # 配送失敗として数え、送り直す結果か。応答が無い(タイムアウト・接続できない・名前解決できない)か、5xxなど。
  # 410などそれ以外の4xxは、相手サーバは動いていて「その宛先は無い」と答えているだけなので数えない。
  # 501も「その配送は受け付けない」という答えなので数えない(Mastodonも送り直さない)。転送(3xx)も数えない。
  # 失敗に数えない応答は、成功(2xx)でなければ成功にも数えない(失敗した日の数を消さない)
  def self.delivery_failure?(result)
    return false if result[:success]

    code = result[:code]
    return true if code.nil?
    return false if code == 501

    code >= 500 || RETRYABLE_CLIENT_ERRORS.include?(code)
  end

  # 配送の失敗を記録する。同じ日の2回目からの失敗は、失敗した日の数を増やさない
  # 同じサーバ宛ての配送は並行して走るため、同時に初回の記録を作ろうとしたら作り直す
  def self.record_failure(domain, error_message = nil)
    attempts ||= 0
    server = find_or_initialize_by(domain: normalize_domain_name(domain))
    now = Time.current
    today = now.utc.to_date

    server.assign_attributes(first_error_at: now, error_count: 0, auto_detected: true) if server.new_record?
    was_unavailable = server.unavailable?
    server.failure_days += 1 if server.last_failure_on != today
    server.assign_attributes(reason: error_message.to_s.start_with?('Timeout') ? 'timeout' : 'error',
                             last_error_at: now, last_failure_on: today, error_count: server.error_count + 1,
                             last_error_message: error_message)
    server.save!
    Announcement.delivery_stopped(server.domain) if server.unavailable? && !was_unavailable
    server
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    attempts += 1
    retry if attempts < 2
    raise
  end

  # 配送か受信に成功したサーバの失敗記録を消し、配送を再開する。配送を止めていたなら、その知らせを取り下げる
  def self.record_success(domain)
    normalized_domain = normalize_domain_name(domain)
    failure_days = where(domain: normalized_domain).pick(:failure_days)
    return if failure_days.nil?

    where(domain: normalized_domain).delete_all
    Announcement.delivery_resumed(normalized_domain) if failure_days >= FAILURE_DAYS_THRESHOLD
  end

  # ドメインの正規化
  def self.normalize_domain_name(domain)
    return nil if domain.blank?

    domain.to_s.strip.downcase.chomp('.')
  end

  private

  def normalize_domain
    self.domain = self.class.normalize_domain_name(domain)
  end
end
