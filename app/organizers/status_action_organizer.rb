# frozen_string_literal: true

# ステータスアクション（いいね・リブログ処理）を統括するOrganizer
# アクティビティ作成と配信を統合的に管理
class StatusActionOrganizer
  include ActivityDeliveryHelper

  class Result < OrganizerResult
    attr_reader :activity

    def initialize(success:, activity: nil, error: nil)
      @activity = activity
      super(success: success, error: error)
    end
  end

  def self.call(actor, action_type:, status:, original_activity: nil)
    new(actor, action_type: action_type, status: status, original_activity: original_activity).call
  end

  def initialize(actor, action_type:, status:, original_activity: nil)
    @actor = actor
    @action_type = action_type
    @status = status
    @original_activity = original_activity
  end

  # ステータスアクションを実行
  def call
    Rails.logger.info "📝 Processing status action #{@action_type} for status #{@status.id} by #{@actor.username}"

    case @action_type
    when 'like'
      create_like_activity
    when 'undo_like'
      create_undo_like_activity
    when 'announce'
      create_announce_activity
    when 'undo_announce'
      create_undo_announce_activity
    else
      failure("Unsupported action type: #{@action_type}")
    end
  rescue StandardError => e
    Rails.logger.error "❌ Failed to process status action: #{e.message}"
    failure(e.message)
  end

  private

  attr_reader :actor, :action_type, :status, :original_activity

  def success(activity)
    Result.new(success: true, activity: activity)
  end

  def failure(error)
    Result.new(success: false, error: error)
  end

  # Likeアクティビティの作成処理
  def create_like_activity
    activity = Activity.create!(
      ap_id: generate_ap_id,
      activity_type: 'Like',
      actor: @actor,
      target_ap_id: @status.ap_id,
      object_ap_id: nil,
      published_at: Time.current,
      local: true
    )

    queue_activity_delivery(activity)
    Rails.logger.info "👍 Created Like activity #{activity.id} for status #{@status.id}"
    success(activity)
  end

  # Undo Likeアクティビティの作成処理
  # 取り消すLikeの記録が無ければ、送ったLikeも無いので、Undoは送らない(お気に入りの記録は呼び出し側が消す)
  def create_undo_like_activity
    like_activity = find_like_activity
    return success(nil) unless like_activity

    undo_activity = Activity.create!(
      ap_id: generate_ap_id,
      activity_type: 'Undo',
      actor: @actor,
      target_ap_id: like_activity.ap_id,
      object_ap_id: nil,
      raw_data: undo_raw_data(ActivityBuilders::UndoActivityBuilder.like_object(like_activity)),
      published_at: Time.current,
      local: true
    )

    # 送り直しを待っているLikeを止めるため、元のLikeは消す(RedeliverActivityJob#withdrawn?)
    like_activity.destroy

    queue_activity_delivery(undo_activity)
    Rails.logger.info "🔄 Created Undo Like activity #{undo_activity.id} for status #{@status.id}"
    success(undo_activity)
  end

  # Announceアクティビティの作成処理
  def create_announce_activity
    activity = Activity.create!(
      ap_id: generate_ap_id,
      activity_type: 'Announce',
      actor: @actor,
      target_ap_id: @status.ap_id,
      object_ap_id: nil,
      published_at: Time.current,
      local: true
    )

    queue_activity_delivery(activity, to_followers: @status.boostable_by?(@actor))
    Rails.logger.info "🔁 Created Announce activity #{activity.id} for status #{@status.id}"
    success(activity)
  end

  # Undo Announceアクティビティの作成処理
  # 取り消すAnnounceの記録が無ければ、送ったAnnounceも無いので、Undoは送らない(ブーストの記録は呼び出し側が消す)
  def create_undo_announce_activity
    announce_activity = find_announce_activity
    return success(nil) unless announce_activity

    undo_activity = Activity.create!(
      ap_id: generate_ap_id,
      activity_type: 'Undo',
      actor: @actor,
      target_ap_id: announce_activity.ap_id,
      object_ap_id: nil,
      raw_data: undo_raw_data(ActivityBuilders::UndoActivityBuilder.announce_object(announce_activity)),
      published_at: Time.current,
      local: true
    )

    # 送り直しを待っているAnnounceを止めるため、元のAnnounceは消す(RedeliverActivityJob#withdrawn?)
    announce_activity.destroy

    queue_activity_delivery(undo_activity, to_followers: @status.boostable_by?(@actor))
    Rails.logger.info "🔄 Created Undo Announce activity #{undo_activity.id} for status #{@status.id}"
    success(undo_activity)
  end

  # 取り消す活動は元のActivityと一緒に消えるので、Undoに埋め込む内容をここで残す
  def undo_raw_data(undone_object)
    ActivityBuilders::UndoActivityBuilder.raw_data_for(undone_object)
  end

  # ActivityPub IDの生成
  def generate_ap_id
    ApIdGeneration.generate_ap_id
  end

  # Likeアクティビティの検索
  def find_like_activity
    Activity.find_by(
      activity_type: 'Like',
      actor: @actor,
      target_ap_id: @status.ap_id
    )
  end

  # Announceアクティビティの検索
  def find_announce_activity
    Activity.find_by(
      activity_type: 'Announce',
      actor: @actor,
      target_ap_id: @status.ap_id
    )
  end

  # アクティビティ配信の実行
  def queue_activity_delivery(activity, to_followers: false)
    target_inboxes = []

    # 投稿者が自分と異なり、ローカルでない場合のみ投稿者のinboxを追加
    target_inboxes << @status.actor.inbox_url if @status.actor != @actor && !@status.actor.local? && @status.actor.inbox_url.present?

    # ブーストとその取り消しは、フォロワーにも届ける(Mastodonと同じ)。
    # 取り消しが届かなければ、フォロワーのタイムラインにブーストが残る
    target_inboxes.concat(Actor.delivery_inboxes(@actor.followers)) if to_followers

    return if target_inboxes.empty?

    enqueue_send_activity(activity, target_inboxes.uniq)
    Rails.logger.info "📤 Queued activity delivery for activity #{activity.id} to #{target_inboxes.uniq.count} inboxes"
  end
end
