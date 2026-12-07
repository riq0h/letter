# frozen_string_literal: true

class Follow < ApplicationRecord
  include ActivityDeliveryHelper

  # === バリデーション ===
  validates :ap_id, presence: true, uniqueness: true
  validates :follow_activity_ap_id, presence: true

  include SelfReferenceValidation

  # 言語コード(ja、pt-BR など)
  LANGUAGE_FORMAT = /\A[a-z]{2,3}(-[A-Za-z0-9]+)*\z/

  validate :languages_are_language_codes

  # === アソシエーション ===
  belongs_to :actor, inverse_of: :follows
  belongs_to :target_actor, class_name: 'Actor', inverse_of: :reverse_follows

  # === スコープ ===
  scope :accepted, -> { where(accepted: true) }
  scope :pending, -> { where(accepted: false) }
  scope :local, -> { joins(:actor).where(actors: { local: true }) }
  scope :remote, -> { joins(:actor).where(actors: { local: false }) }
  scope :recent, -> { order(created_at: :desc) }

  # 特定のアクターのフォロー関係
  scope :for_actor, ->(actor) { where(actor: actor) }
  scope :targeting_actor, ->(actor) { where(target_actor: actor) }

  # 移行(Move)で旧アカウントのフォローを外すときは、ホームに旧アカウントの投稿を残す
  # (Mastodonの UnfollowService の skip_unmerge と同じ)
  attr_accessor :keep_home_feed

  # === コールバック ===
  before_validation :set_defaults, on: :create
  before_validation :normalize_languages
  after_create :send_follow_activity, if: :should_send_follow_activity?
  after_create :update_follower_counts, if: :accepted?
  after_update :update_follower_counts, if: :saved_change_to_accepted?
  after_destroy :update_follower_counts_on_destroy
  # フォローをやめた・フォローリクエストを取り下げたら、それを指す follow・follow_request の通知も消す
  # (Mastodonの Follow・FollowRequest の has_one :notification, dependent: :destroy と同じ)
  after_destroy -> { Notification.remove_for_activity!('Follow', id) }
  after_destroy :remove_target_from_lists
  after_commit :merge_into_home_feed, on: %i[create update], if: :merge_into_home_feed?
  after_commit :remove_from_home_feed, on: :destroy, if: :remove_from_home_feed?
  after_commit :apply_show_reblogs_to_home_feed, on: :update, if: :show_reblogs_changed_for_home_feed?

  # === 状態管理メソッド ===

  def accepted?
    accepted
  end

  def pending?
    !accepted
  end

  # この言語の投稿をホームに出すか(Mastodonの FeedManager#filter_from_home と同じ)。
  # 言語を選んでいないフォローと、言語の分からない投稿は、すべて出す
  def wants_language?(language)
    return true if languages.blank? || language.blank?

    primary = language.to_s.downcase.split('-').first
    languages.any? { |wanted| wanted.downcase.split('-').first == primary }
  end

  def accept!
    return if accepted?

    update!(
      accepted: true,
      accepted_at: Time.current
    )

    # Accept アクティビティを作成（ローカルユーザが承認する場合）
    create_accept_activity if target_actor.local?
  end

  def reject!
    return unless pending?

    notify_rejection
    destroy
  end

  # こちらのユーザをフォローしている他サーバの相手を、フォロワーから外す(MastodonのRemove from followers)
  def remove_follower!
    notify_rejection
    destroy
  end

  def unfollow!
    # Undo アクティビティを作成（ローカルユーザがフォロー解除する場合）
    create_undo_activity if actor.local?

    destroy
  end

  # 相手(他サーバのアカウント)の id が変わったときに、新しい id へフォローを申し込み直す
  # (MastodonのRefollowWorkerが、こちらでフォローを外してから同じ設定でフォローし直すのと同じ)。
  # 新しい id のサーバはこのフォローを知らないので、新しい申し込みの id で申し込み中に戻し、Follow を送る。
  # ブーストの表示・通知・言語の選択はそのまま。ホームに入っている投稿は外さない
  def request_again!
    return unless actor.local? && !target_actor.local?

    was_accepted = accepted?
    new_ap_id = generate_follow_ap_id
    update!(ap_id: new_ap_id, follow_activity_ap_id: new_ap_id, accepted: false, accepted_at: nil)
    if was_accepted
      adjust_remote_follower_counts(-1)
      UpdateFollowerCountsJob.perform_later(actor_id, target_actor_id)
    end
    send_follow_activity
  end

  # === ActivityPub関連メソッド ===

  def create_accept_activity
    activity = Activity.create!(
      ap_id: ApIdGeneration.generate_ap_id,
      activity_type: 'Accept',
      actor: target_actor,
      target_ap_id: follow_activity_ap_id,
      published_at: Time.current,
      local: true,
      processed: true
    )

    # Accept アクティビティを外部に送信
    SendAcceptJob.perform_later(self)

    activity
  end

  private

  def set_defaults
    set_activity_ids
    set_default_accepted_status
    auto_accept_local_follows
  end

  # 空の指定は「すべての言語」(NULL)にする(Mastodonの Follow と同じ)
  def normalize_languages
    self.languages = Array.wrap(languages).map { |language| language.to_s.strip }.compact_blank.uniq.presence
  end

  def languages_are_language_codes
    return if languages.blank? || languages.all? { |language| language.match?(LANGUAGE_FORMAT) }

    errors.add(:languages, :invalid)
  end

  def set_activity_ids
    self.ap_id = generate_follow_ap_id if ap_id.blank?
    self.follow_activity_ap_id = ap_id if follow_activity_ap_id.blank?
  end

  def set_default_accepted_status
    self.accepted = false if accepted.nil?
  end

  def auto_accept_local_follows
    return unless should_auto_accept?

    self.accepted = true
    self.accepted_at = Time.current
  end

  def should_auto_accept?
    actor&.local? && target_actor&.local? && !target_actor.manually_approves_followers
  end

  def update_follower_counts
    return unless accepted?

    adjust_remote_follower_counts(1)
    # 非同期でカウンターを更新
    UpdateFollowerCountsJob.perform_later(actor.id, target_actor.id)
  rescue StandardError => e
    Rails.logger.error "Failed to update follower counts: #{e.message}"
    # 同期的にフォールバック
    update_follower_counts_sync
  end

  def update_follower_counts_on_destroy
    return unless accepted?

    adjust_remote_follower_counts(-1)
    # 削除処理中のfrozenオブジェクトを避けるため、IDを保存
    actor_id = actor.id
    target_actor_id = target_actor.id

    UpdateFollowerCountsJob.perform_later(actor_id, target_actor_id)
  rescue StandardError => e
    Rails.logger.error "Failed to update follower counts: #{e.message}"
    update_follower_counts_sync
  end

  # 他サーバのアカウントの数は、相手のサーバから読んだ値を1だけ増減する(Mastodonの Follow の
  # increment_cache_counters / decrement_cache_counters と同じ)。このサーバのアカウントの数は、
  # UpdateFollowerCountsJob がこちらの記録から数え直す
  def adjust_remote_follower_counts(delta)
    actor&.adjust_remote_count!(:following_count, delta)
    target_actor&.adjust_remote_count!(:followers_count, delta)
  rescue StandardError => e
    Rails.logger.error "Failed to adjust remote follower counts: #{e.message}"
  end

  def update_follower_counts_sync
    # 削除処理中のfrozenオブジェクトを避けるため、IDから再取得
    actor_record = Actor.find(actor_id)
    target_actor_record = Actor.find(target_actor_id)

    actor_record.update_following_count!
    target_actor_record.update_followers_count!
  rescue StandardError => e
    Rails.logger.error "Failed to sync follower counts: #{e.message}"
  end

  # フォローやフォローリクエストが消えたら、相手を自分のリストからも外す。外す・取り下げる・断られる・
  # ブロックするのどれでも同じ(Mastodonの list_accounts は follows・follow_requests に
  # on_delete: :cascade で付いている)。リストのタイムラインは所属から組むので、相手の投稿もリストから消える
  def remove_target_from_lists
    ListMembership.where(actor_id: target_actor_id, list_id: List.where(actor_id: actor_id).select(:id)).delete_all
  end

  # フォローが成立したら、相手の最近の投稿とブーストをホームに入れる(Mastodonの MergeWorker と同じ)
  def merge_into_home_feed
    MergeHomeFeedJob.perform_later(target_actor_id)
  end

  def merge_into_home_feed?
    accepted? && (previously_new_record? || saved_change_to_accepted?) && Actor.exists?(id: actor_id, local: true)
  end

  # フォローをやめた相手の投稿とブーストを、ホームから外す(Mastodonの unmerge_from_home と同じ)。
  # 自分で外したときだけでなく、ブロックや相手のRejectで外れたときも同じ
  def remove_from_home_feed
    HomeFeedManager.remove_by_actor(target_actor_id)
  end

  def remove_from_home_feed?
    accepted? && !keep_home_feed && Actor.exists?(id: actor_id, local: true)
  end

  # ブーストを出さないようにしたら、ホームにある相手のブーストを外す。出すように戻したら、最近のブーストを入れ直す
  def apply_show_reblogs_to_home_feed
    if show_reblogs?
      MergeHomeFeedJob.perform_later(target_actor_id)
    else
      HideReblogsFromHomeFeedJob.perform_later(target_actor_id)
    end
  end

  def show_reblogs_changed_for_home_feed?
    saved_change_to_show_reblogs? && accepted? && Actor.exists?(id: actor_id, local: true)
  end

  # 相手のサーバにフォローを断ったことを伝える(相手側のフォローも外れる)
  def notify_rejection
    return unless target_actor&.local? && actor && !actor.local?

    SendRejectFollowJob.perform_later(target_actor.id, actor.id, follow_activity_ap_id)
  end

  def create_undo_activity
    activity = Activity.create!(
      ap_id: ApIdGeneration.generate_ap_id,
      activity_type: 'Undo',
      actor: actor,
      target_ap_id: follow_activity_ap_id,
      raw_data: ActivityBuilders::UndoActivityBuilder.raw_data_for(ActivityBuilders::UndoActivityBuilder.follow_object(self)),
      published_at: Time.current,
      local: true,
      processed: true
    )

    # Undo アクティビティを外部に送信
    enqueue_send_activity(activity, [target_actor.inbox_url]) if target_actor && !target_actor.local?

    activity
  end

  def generate_follow_ap_id
    return unless actor&.local?

    ApIdGeneration.generate_ap_id
  end

  def should_send_follow_activity?
    # ローカルユーザが外部ユーザをフォローする場合のみ送信
    actor&.local? && target_actor && !target_actor.local?
  end

  def send_follow_activity
    Rails.logger.info "📤 Creating and queuing Follow activity for follow #{id}"

    # Activityレコードを作成
    Activity.create!(
      ap_id: follow_activity_ap_id,
      activity_type: 'Follow',
      actor: actor,
      target_ap_id: target_actor.ap_id,
      published_at: Time.current,
      local: true,
      processed: false
    )

    SendFollowJob.perform_later(self)
  end
end
