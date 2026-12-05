# frozen_string_literal: true

# ActivityPubのCreateアクティビティ処理を統括するOrganizer。
# 投稿の保存は、取得した投稿と同じ RemoteStatusImporter で行う(投稿と、それに付くものを1つのトランザクションで保存する)。
# 手元にある投稿のCreateでは、Mastodon(ActivityPub::Activity::Create#create_status)と同じく作り直さず、
# 内容も変えない(編集はUpdateで届く)。
class CreateActivityOrganizer
  include DatabaseLockRetryable

  # データベースのロックなど、送り直してもらえば取り込めるはずの失敗。ジョブはこれを投げてやり直す
  class RetryableFailure < StandardError; end

  class Result < OrganizerResult
    attr_reader :object

    def initialize(success:, object: nil, error: nil, retryable: false)
      @object = object
      @retryable = retryable
      super(success: success, error: error)
    end

    # 送り直してもらえば取り込めるはずの失敗か。受信の処理は、このとき5xxを返して相手に送り直してもらう
    def retryable?
      @retryable
    end
  end

  def self.call(activity, sender, preserve_relay_info: nil)
    new(activity, sender, preserve_relay_info: preserve_relay_info).call
  end

  def initialize(activity, sender, preserve_relay_info: nil)
    @activity = activity
    @sender = sender
    @preserve_relay_info = preserve_relay_info
  end

  # Create アクティビティを処理
  def call
    Rails.logger.info '📝 Processing Create activity'

    object_data = @activity['object']

    return failure('Invalid object in Create activity') unless valid_create_object?(object_data)
    # 投稿のidは送信者と同じホストでなければならない(他サーバのidを先取り・かたる投稿の排除。
    # Mastodonも同じ確認をしている)
    return failure('Object id is not on the sender host') unless object_on_sender_host?(object_data)

    existing = ActivityPubObject.find_by(ap_id: object_data['id'])
    return handle_existing_object(existing) if existing

    # Voteオブジェクトは特別処理
    if vote_object?(object_data)
      handle_vote_activity_only(object_data)
      return success(nil)
    end

    success(import_object(object_data))
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
    # 同じ投稿が並行して保存された(取得と受信が重なったときなど)なら、保存済みとして扱う
    return success(nil) if object_data.is_a?(Hash) && ActivityPubObject.exists?(ap_id: object_data['id'])

    Rails.logger.error "Create activity processing failed: #{e.message}"
    failure(e.message)
  rescue StandardError => e
    # ロックの競合で保存できなかったときは、何も残っていないので、送り直してもらえば取り込める
    Rails.logger.error "Create activity processing failed: #{e.message}"
    failure(e.message, retryable: database_lock_error?(e))
  end

  private

  attr_reader :activity, :sender, :preserve_relay_info

  def success(object)
    Result.new(success: true, object: object)
  end

  def failure(error, retryable: false)
    Result.new(success: false, error: error, retryable: retryable)
  end

  def valid_create_object?(object_data)
    object_data.is_a?(Hash)
  end

  def object_on_sender_host?(object_data)
    return true if ActivityPubOrigin.same_host?(object_data['id'], @sender&.ap_id)

    Rails.logger.warn "🛡️ Rejected Create: object #{object_data['id']} is not on the host of sender #{@sender&.ap_id}"
    false
  end

  # 手元にある投稿のCreate。作り直さず、内容も変えない。作者本人から届いたときだけ、次の2つを補う。
  # - ピン留めとしてだけ取り込んでいた投稿(is_pinned_only)は、通常の投稿にする
  # - フォローしている相手の投稿なら、ホームに無ければ入れる(Mastodonの postprocess_audience_and_deliver と同じ)
  def handle_existing_object(existing)
    Rails.logger.info "📝 Object already exists: #{existing.ap_id}"
    return success(nil) unless existing.actor_id == @sender&.id

    with_database_lock_retry { existing.promote_from_pinned_only! } if existing.is_pinned_only
    HomeFeedManager.add_status(existing)
    success(nil)
  end

  def vote_object?(object_data)
    return true if object_data['type'] == 'Vote'

    # Mastodon形式: Note型でnameとinReplyToを持ち、inReplyTo先がPollを持ち、nameが選択肢のどれかと同じ。
    # 選択肢と一致しないnameの返信は、通常の返信として取り込む
    return false unless object_data['name'].present? && object_data['inReplyTo'].present?

    target = ActivityPubObject.find_by(ap_id: object_data['inReplyTo'])
    poll = target&.poll
    return false unless poll.present? && poll.option_titles.include?(object_data['name'])

    # 他サーバの投票への票は、票と判定して捨てる(本文の無い投稿として保存しない)。
    # 本文のある返信は、票ではなく通常の返信として取り込む
    target.local? || object_data['content'].blank?
  end

  def import_object(object_data)
    RemoteStatusImporter.new(object_data, @sender, relay: @preserve_relay_info, pushed: true).import!
  end

  def handle_vote_activity_only(object_data)
    return if object_data['inReplyTo'].blank?

    target_object = ActivityPubObject.find_by(ap_id: object_data['inReplyTo'])
    # 票を数えるのは自サーバの投票だけ(Mastodonと同じ)。他サーバの投票への票は、そのサーバが数える。
    # ここで何もせずに返すことで、他サーバの投票への票を捨てている(vote_object? はそれも票と判定する)
    return unless target_object&.local? && target_object.poll

    poll = target_object.poll
    choice_name = object_data['name'] || object_data['content']
    choice_index = poll.option_titles.index(choice_name)
    return unless choice_index
    return if poll.expired?

    # 投票者は署名した送信者(Mastodonと同じ)。attributedToが送信者以外を指す票は、他人の名義なので数えない
    attributed_to = ActivityPubOrigin.value_or_id(object_data['attributedTo'])
    return if attributed_to.present? && attributed_to != @sender&.ap_id

    voter = @sender
    return unless voter

    Poll.transaction do
      poll.lock!
      poll.poll_votes.create!(actor: voter, choice: choice_index)
      poll.save!
    end
    poll.distribute_tallies_later

    Rails.logger.info "🗳️ Vote processed for poll #{poll.id}: #{choice_name}"
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    Rails.logger.debug { "Vote already recorded or invalid: #{e.message}" }
  rescue StandardError => e
    Rails.logger.error "Failed to process vote: #{e.message}"
  end
end
