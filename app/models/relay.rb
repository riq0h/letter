# frozen_string_literal: true

class Relay < ApplicationRecord
  validates :inbox_url, presence: true, uniqueness: true, format: { with: URI::DEFAULT_PARSER.make_regexp(%w[http https]) }
  validates :state, inclusion: { in: %w[idle pending accepted rejected] }

  # 向き。bidirectional(双方向)は公開投稿を送り、リレーが中継した投稿も受け取る。
  # broadcast(送るだけ)は公開投稿を送るが、リレーが中継した投稿は受け取らない(Mastodonの Relay#direction と同じ)。
  # 購読(Follow)はどちらの向きでも同じで、向きを変えても申し込み直さない
  DIRECTIONS = %w[bidirectional broadcast].freeze
  validates :direction, inclusion: { in: DIRECTIONS }

  # 消す前に外す印を、1回の更新で外す投稿の数
  RELEASE_BATCH_SIZE = 1_000

  has_many :activity_pub_objects, dependent: :nullify

  scope :enabled, -> { where(state: 'accepted') }
  scope :pending, -> { where(state: 'pending') }
  scope :accepted, -> { enabled }
  # 購読している(承認待ちを含む)リレー。受信のときに、送り主・中継したサーバがリレーかを見分けるのに使う
  scope :subscribed, -> { where(state: %w[accepted pending]) }

  before_validation :normalize_inbox_url
  before_destroy :ensure_disabled
  # 購読の状態が変わったら、もう当てはまらないお知らせ(返事が無い・断られた)を取り下げる
  after_update_commit -> { Announcement.relay_state_changed(self) }, if: :saved_change_to_state?
  after_destroy_commit -> { Announcement.relay_removed(self) }

  def pending?
    state == 'pending'
  end

  def accepted?
    state == 'accepted'
  end

  def rejected?
    state == 'rejected'
  end

  def idle?
    state == 'idle'
  end

  # リレーが中継した投稿を受け取る向きか
  def bidirectional?
    direction == 'bidirectional'
  end

  def reject!
    update!(state: 'rejected')
  end

  # 承認待ちのリレーが中継を送ってきた。購読の申し込みへの応答(Accept)を取りこぼしていても、
  # 中継が届くなら購読は成り立っているので承認済みにする。その間に購読をやめていたら変えない
  def accept_on_relayed_activity!
    accepted = Relay.where(id: id, state: 'pending').update_all(state: 'accepted', last_error: nil, updated_at: Time.current)
    Announcement.relay_state_changed(self) if accepted.positive?
  end

  # このリレーから届いた投稿の印(relay_id)を、RELEASE_BATCH_SIZE 件ずつ別々の更新で外す。
  # 消す前に呼んでおくと、消すときの nullify が一度に大量の行を更新して書き込みのロックを長く握らない。
  # 外した投稿は relay_id の索引から抜けるので、毎回索引の先頭から読めばよく、並べ替えは要らない
  def release_objects_in_batches
    loop do
      released = activity_pub_objects.limit(RELEASE_BATCH_SIZE).update_all(relay_id: nil)
      break if released < RELEASE_BATCH_SIZE
    end
  end

  # 同じリレーがすでに登録されているか。受信箱が同じか、覚えているアクターが同じなら同じリレーとみなす
  # (受信箱のURLで登録したものと、ハンドルで登録したものを区別しない)
  def already_registered?
    normalize_inbox_url
    same = Relay.where(inbox_url: inbox_url)
    same = same.or(Relay.where(actor_uri: self[:actor_uri])) if self[:actor_uri].present?
    same.where.not(id: id).exists?
  end

  # リレーのアクターURIを取得（DB保存値優先、未設定時はinbox_urlから導出）。
  # 導出したURIが違っていても、購読の申し込みへの応答(Accept)の送り主から覚え直す(RelayActivityHandling)
  def actor_uri
    self[:actor_uri].presence || derive_actor_uri
  end

  # リレーのドメインを取得
  def domain
    return if inbox_url.blank?

    begin
      URI.parse(inbox_url).host
    rescue URI::InvalidURIError
      nil
    end
  end

  private

  def derive_actor_uri
    return if inbox_url.blank?

    uri = URI.parse(inbox_url)
    "#{uri.scheme}://#{uri.host}#{":#{uri.port}" if uri.port != uri.default_port}/actor"
  rescue URI::InvalidURIError
    nil
  end

  def ensure_disabled
    return unless accepted? || pending?

    RelayUnfollowService.new.call(self)
  rescue StandardError => e
    Rails.logger.error "Failed to unfollow relay on destroy: #{e.message}"
  end

  # 入力された受信箱のURLを、末尾の / を除いてそのまま使う(/inbox 以外の受信箱を持つリレーもある)。
  # ドメインだけが入力されたときは、多くのリレーと同じ /inbox とみなす
  def normalize_inbox_url
    return if inbox_url.blank?

    self.inbox_url = inbox_url.strip.sub(/\/+\z/, '')
    self.inbox_url = "#{inbox_url}/inbox" if inbox_url.match?(/\Ahttps?:\/\/[^\/]+\z/i)
  end
end
