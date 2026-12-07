# frozen_string_literal: true

# ActivityPubのCreateアクティビティ処理を統括するOrganizer。
# 投稿の保存は、取得した投稿と同じ RemoteStatusImporter で行う(投稿と、それに付くものを1つのトランザクションで保存する)。
# 手元にある投稿のCreateでは、Mastodon(ActivityPub::Activity::Create#create_status)と同じく作り直さず、
# 内容も変えない(編集はUpdateで届く)。
class CreateActivityOrganizer
  include ActivityPubVisibilityHelper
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

  # fetched: こちらの都合で取りに行った投稿(引用リクエストの確認など)。こちらとの関わりを確かめずに保存する
  # delivered_to: 個人のinboxに届いたときの、そのinboxの持ち主
  def self.call(activity, sender, preserve_relay_info: nil, fetched: false, delivered_to: nil)
    new(activity, sender, preserve_relay_info: preserve_relay_info, fetched: fetched, delivered_to: delivered_to).call
  end

  def initialize(activity, sender, preserve_relay_info: nil, fetched: false, delivered_to: nil)
    @activity = activity
    @sender = sender
    @preserve_relay_info = preserve_relay_info
    @fetched = fetched
    @delivered_to = delivered_to
  end

  # 届いた内容(作者本人のものとは確かめていない)のかぎりで、リレーが中継したことを理由にしなくても、
  # こちらのだれかと関わる投稿か。「送るだけ」のリレーが中継した投稿を、元のサーバへ取りに行くかを決めるのに使う。
  # 投稿がURLだけで届いたときは、返信先や引用元が分からないので関わりがあるものとし、取り直した中身で判定する
  # (Mastodonも取りに行ってから判定する)
  def self.concerns_local_accounts?(activity, sender)
    new(activity, sender).concerns_local_accounts?
  end

  def concerns_local_accounts?
    object_data = ActivityPubVisibilityHelper.with_activity_audience(@activity)
    return true unless object_data.is_a?(Hash)

    related_to_local_activity?(object_data)
  end

  # Create アクティビティを処理
  def call
    Rails.logger.info '📝 Processing Create activity'

    object_data = ActivityPubVisibilityHelper.with_activity_audience(@activity)

    return failure('Invalid object in Create activity') unless valid_create_object?(object_data)
    # 削除が先に届いていた投稿は作らない(MastodonのActivityPub::Activity::Create と同じ)
    return success(nil) if DeleteArrivedFirst.recorded?(@sender, object_data['id'])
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

    return success(nil) unless acceptable_object_type?(object_data)
    return success(nil) unless related_to_local_activity?(object_data)

    success(import_object(object_data))
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
    # 同じ投稿が並行して保存された(取得と受信が重なったときなど)なら、保存済みとして扱う
    return success(nil) if object_data.is_a?(Hash) && ActivityPubObject.exists?(ap_id: object_data['id'])

    # 届いた文書が保存できる内容ではなかった(相手のサーバの事情)
    Rails.logger.warn "⚠️ Create activity could not be saved: #{e.class}: #{e.message}"
    failure(e.message)
  rescue StandardError => e
    # ロックの競合で保存できなかったときは、何も残っていないので、送り直してもらえば取り込める
    if database_lock_error?(e)
      Rails.logger.warn "🔒 Create activity not saved while the database was busy: #{e.message}"
      return failure(e.message, retryable: true)
    end

    Rails.logger.error "💥 Create activity processing failed: #{e.class}: #{e.message}"
    failure(e.message)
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

  # 投稿として取り込める種類だけを受け取る(MastodonのActivityPub::Activity#unsupported_object_type? と同じ)。
  # typeの無い文書はNoteとして扱う
  def acceptable_object_type?(object_data)
    return true if RemoteObjectConversion.acceptable?(object_data['type'] || 'Note')

    Rails.logger.info "📝 Ignored Create of unsupported type #{object_data['type'].inspect}: #{object_data['id']}"
    false
  end

  # こちらのだれとも関わりのない投稿は保存しない
  # (MastodonのActivityPub::Activity::Create#related_to_local_activity? と同じ)。
  # 引用元がこちらの投稿のものは、Mastodonには無い条件だが保存する
  def related_to_local_activity?(object_data)
    return true if @fetched

    related = case determine_visibility(object_data)
              when 'public', 'unlisted'
                followed_by_local_accounts? || requested_through_relay? || responds_to_followed_account?(object_data) ||
                addresses_local_accounts?(object_data) || quotes_local_post?(object_data)
              when 'private'
                followed_by_local_accounts? || addresses_local_accounts?(object_data)
              else
                addresses_local_accounts?(object_data)
              end
    Rails.logger.info "📝 Ignored Create unrelated to local activity: #{object_data['id']} from #{@sender&.ap_id}" unless related
    related
  end

  def followed_by_local_accounts?
    followed_by_local_accounts_of?(@sender)
  end

  def followed_by_local_accounts_of?(actor)
    actor.present? && Follow.accepted.exists?(target_actor_id: actor.id, actor_id: Actor.local.select(:id))
  end

  # 購読している(承認待ちを含む)リレーが中継した投稿か
  def requested_through_relay?
    relay = receiving_relay
    relay.present? && (relay.accepted? || relay.pending?)
  end

  # 中継したリレーのうち、中継を受け取る向き(双方向)のもの。「送るだけ」のリレーが中継した投稿は、
  # 受け取る理由にせず、リレーから届いた投稿の印も付けない(Mastodonの Relay.may_forward_to_mastodon と同じ)
  def receiving_relay
    @preserve_relay_info if @preserve_relay_info&.bidirectional?
  end

  # こちらの投稿か、こちらがフォローしている人の投稿への返信か
  def responds_to_followed_account?(object_data)
    replied_to_uri = ActivityPubOrigin.value_or_id(object_data['inReplyTo'])
    return false if replied_to_uri.blank?

    replied_to = ActivityPubObject.find_by(ap_id: replied_to_uri)
    return false unless replied_to

    replied_to.local? || followed_by_local_accounts_of?(replied_to.actor)
  end

  # こちらのだれかに宛てた投稿か(宛先か、メンションにこちらのアカウントがある)
  def addresses_local_accounts?(object_data)
    return true if @delivered_to&.local?

    uris = audience_uris(object_data) + extract_mentions_from_tags(object_data['tag'])
    uris = uris.grep(String).uniq
    uris.any? && Actor.local.exists?(ap_id: uris)
  end

  def audience_uris(object_data)
    to = object_data['to'] || @activity['to']
    cc = object_data['cc'] || @activity['cc']
    (Array.wrap(to) + Array.wrap(cc)).map { |recipient| ActivityPubOrigin.value_or_id(recipient) }
  end

  def quotes_local_post?(object_data)
    uris = QuotePost::QUOTE_KEYS.filter_map { |key| ActivityPubOrigin.value_or_id(object_data[key]) }
    uris.any? && ActivityPubObject.exists?(ap_id: uris, local: true)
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
    in_reply_to = ActivityPubOrigin.value_or_id(object_data['inReplyTo'])
    return false unless object_data['name'].present? && in_reply_to.present?

    target = ActivityPubObject.find_by(ap_id: in_reply_to)
    poll = target&.poll
    return false unless poll.present? && poll.option_titles.include?(object_data['name'])

    # 他サーバの投票への票は、票と判定して捨てる(本文の無い投稿として保存しない)。
    # 本文のある返信は、票ではなく通常の返信として取り込む
    target.local? || object_data['content'].blank?
  end

  def import_object(object_data)
    RemoteStatusImporter.new(object_data, @sender, relay: receiving_relay, pushed: true).import!
  end

  def handle_vote_activity_only(object_data)
    in_reply_to = ActivityPubOrigin.value_or_id(object_data['inReplyTo'])
    return if in_reply_to.blank?

    target_object = ActivityPubObject.find_by(ap_id: in_reply_to)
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
    Rails.logger.error "Failed to process vote: #{e.class}: #{e.message}"
  end
end
