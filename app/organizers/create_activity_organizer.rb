# frozen_string_literal: true

# ActivityPubのCreateアクティビティ処理を統括するOrganizer
class CreateActivityOrganizer
  include ActivityPubVisibilityHelper
  include ActivityPubMediaHandler
  include ActivityPubConversationHandler
  include ActivityPubUtilityHelpers
  include EmojiTagProcessing
  include DatabaseLockRetryable

  class Result < OrganizerResult
    attr_reader :object

    def initialize(success:, object: nil, error: nil)
      @object = object
      super(success: success, error: error)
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
    return success(nil) if handle_existing_object?(object_data)

    # Voteオブジェクトは特別処理
    if vote_object?(object_data)
      handle_vote_activity_only(object_data)
      return success(nil)
    end

    # 新しいオブジェクトを作成
    object = create_new_object(object_data)
    return failure('Failed to create object') unless object

    # 関連データの処理
    process_object_associations(object, object_data)
    update_related_data(object)

    HomeFeedManager.add_status(object)

    Rails.logger.info "📝 Object created: #{object.id}"
    success(object)
  rescue StandardError => e
    Rails.logger.error "Create activity processing failed: #{e.message}"
    failure(e.message)
  end

  private

  attr_reader :activity, :sender, :preserve_relay_info

  def success(object)
    Result.new(success: true, object: object)
  end

  def failure(error)
    Result.new(success: false, error: error)
  end

  def valid_create_object?(object_data)
    object_data.is_a?(Hash)
  end

  def object_on_sender_host?(object_data)
    return true if ActivityPubOrigin.same_host?(object_data['id'], @sender&.ap_id)

    Rails.logger.warn "🛡️ Rejected Create: object #{object_data['id']} is not on the host of sender #{@sender&.ap_id}"
    false
  end

  def handle_existing_object?(object_data)
    if ActivityPubObject.find_by(ap_id: object_data['id'])
      Rails.logger.warn "⚠️ Object already exists: #{object_data['id']}"
      true
    else
      false
    end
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

  def create_new_object(object_data)
    # 一過性のDBロック競合で連合投稿を取りこぼさないよう短時間リトライする
    with_database_lock_retry do
      ActivityPubObject.create!(build_object_attributes(object_data))
    end
  rescue StandardError => e
    Rails.logger.error "❌ Failed to create object: #{e.message}"
    nil
  end

  def build_object_attributes(object_data)
    attributes = {
      ap_id: object_data['id'],
      actor: @sender,
      object_type: object_data['type'] || 'Note',
      content: object_data['content'] || '',
      content_plaintext: ActivityPub::HtmlStripper.strip(object_data['content'] || ''),
      summary: object_data['summary'],
      url: ActivityPubOrigin.http_url(object_data['url']),
      in_reply_to_ap_id: object_data['inReplyTo'],
      conversation_ap_id: object_data['conversation'],
      published_at: parse_published_date(object_data['published']),
      sensitive: object_data['sensitive'] || false,
      visibility: determine_visibility(object_data),
      raw_data: object_data.to_json,
      local: false,
      favourites_count: extract_collection_count(object_data['likes']),
      reblogs_count: extract_collection_count(object_data['shares']),
      replies_count: extract_collection_count(object_data['replies'])
    }

    # リレー経由の投稿の場合はrelay_idを設定
    attributes[:relay_id] = @preserve_relay_info.id if @preserve_relay_info

    attributes
  end

  def process_object_associations(object, object_data)
    handle_media_attachments(object, object_data)
    handle_mentions(object, object_data)
    handle_emojis(object, object_data)
    handle_hashtags(object, object_data)
    handle_poll(object, object_data) if poll_object?(object_data)
    handle_quote_post(object, object_data) if quote_post_object?(object_data)
    handle_direct_message_conversation(object, object_data) if object.visibility == 'direct'
  end

  def update_related_data(object)
    update_reply_count_if_needed(object)
  end

  def poll_object?(object_data)
    result = object_data['type'] == 'Question' || object_data['oneOf'] || object_data['anyOf']
    Rails.logger.debug do
      "poll_object? check: type=#{object_data['type']}, " \
        "oneOf=#{object_data['oneOf']}, anyOf=#{object_data['anyOf']}, result=#{result}"
    end
    result
  end

  def quote_post_object?(object_data)
    object_data['quoteUrl'] || object_data['_misskey_quote'] || object_data['quoteUri']
  end

  def handle_mentions(object, object_data)
    # tagは単一オブジェクトのこともある。Array()は単一Hashをペア配列に変換して
    # tag['type']でTypeErrorになるため、Array.wrap+Hashガードで正規化する
    tags = Array.wrap(object_data['tag'])
    mention_tags = tags.select { |tag| tag.is_a?(Hash) && tag['type'] == 'Mention' }

    mention_tags.each do |mention_tag|
      href = mention_tag['href']
      next unless href

      # ローカルアクターかチェック
      mentioned_actor = Actor.find_by(ap_id: href)
      next unless mentioned_actor&.local?

      # Mentionレコード作成
      Mention.create!(
        object: object,
        actor: mentioned_actor,
        ap_id: "#{object.ap_id}#mention-#{mentioned_actor.id}"
      )

      Rails.logger.info "💬 Mention created: #{mentioned_actor.username}"
    end
  rescue StandardError => e
    Rails.logger.error "Failed to handle mentions: #{e.message}"
  end

  def handle_emojis(object, object_data)
    remote_domain = extract_domain_from_uri(object.ap_id)
    process_emoji_tags(object_data['tag'], domain: remote_domain)
  end

  def handle_hashtags(object, object_data)
    # Array()だと単一Hashのtagがペア配列化されハッシュタグを取りこぼすためArray.wrapを使う
    tags = Array.wrap(object_data['tag'])
    hashtag_tags = tags.select { |t| t.is_a?(Hash) && t['type'] == 'Hashtag' && t['name'].present? }

    hashtag_tags.each do |hashtag_tag|
      tag_name = hashtag_tag['name'].delete_prefix('#')
      next if tag_name.blank?

      tag = Tag.find_or_create_by_display_name(tag_name)
      next unless tag

      ObjectTag.find_or_create_by(object: object, tag: tag)
    end
  rescue StandardError => e
    Rails.logger.error "Failed to handle hashtags: #{e.message}"
  end

  def update_reply_count_if_needed(object)
    return unless object.in_reply_to_ap_id

    UpdateReplyCountJob.perform_later(object.in_reply_to_ap_id)
  end

  def update_pin_posts_if_needed(actor)
    return unless actor && !actor.local? && actor.featured_url.present?

    # Solid Cache ベースの重複防止（競合状態対策）
    cache_key = "pin_posts_job:#{actor.id}"
    return if Rails.cache.read(cache_key)

    # 最後にpin投稿を更新してから24時間経過している場合のみ更新
    last_pin_update = actor.pinned_statuses.maximum(:updated_at)
    if last_pin_update.nil?
      # Pin投稿が一度も更新されていない場合は最後のオブジェクト作成から6時間制限
      last_activity = actor.objects.maximum(:created_at)
      return if last_activity && last_activity < 6.hours.ago
    elsif last_pin_update > 24.hours.ago
      return
    end

    # 既に実行待ちのジョブがある場合は重複を避ける（SQLレベルでフィルタ）
    existing_job_count = SolidQueue::Job.where(class_name: 'UpdatePinPostsJob')
                                        .where('created_at > ?', 1.hour.ago)
                                        .where('arguments LIKE ?', "%#{actor.id}%")
                                        .count

    return if existing_job_count.positive?

    # キャッシュに記録（1時間）
    Rails.cache.write(cache_key, true, expires_in: 1.hour)

    Rails.logger.info "🔄 Updating pin posts for #{actor.username}@#{actor.domain} (activity-based)"
    UpdatePinPostsJob.perform_later(actor.id)
  rescue StandardError => e
    Rails.logger.error "❌ Failed to trigger pin posts update for #{actor.username}@#{actor.domain}: #{e.message}"
  end

  def handle_poll(object, object_data)
    poll_options = object_data['oneOf'] || object_data['anyOf']
    return if poll_options.blank?

    options = poll_options.map do |option|
      {
        'title' => option['name'],
        'votes_count' => option.dig('replies', 'totalItems') || 0
      }
    end

    expires_at = parse_poll_expiry(object_data)
    total_votes = options.sum { |o| o['votes_count'] }

    poll = Poll.create!(
      object: object,
      options: options,
      expires_at: expires_at,
      multiple: object_data['anyOf'].present?,
      hide_totals: false,
      votes_count: total_votes,
      voters_count: object_data['votersCount'] || total_votes
    )

    schedule_poll_expiration_job(poll)

    Rails.logger.info "📊 Poll created with #{options.count} options for object #{object.id}, poll ID: #{poll.id}"
    poll
  rescue StandardError => e
    Rails.logger.error "❌ Failed to create poll: #{e.message}"
    Rails.logger.error "Poll creation stacktrace: #{e.backtrace.join("\n")}"
    raise
  end

  def parse_poll_expiry(object_data)
    closed = object_data['closed']
    if closed.is_a?(String)
      Time.zone.parse(closed)
    elsif object_data['endTime'].present?
      Time.zone.parse(object_data['endTime'])
    else
      1.day.from_now
    end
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

    Rails.logger.info "🗳️ Vote processed for poll #{poll.id}: #{choice_name}"
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    Rails.logger.debug { "Vote already recorded or invalid: #{e.message}" }
  rescue StandardError => e
    Rails.logger.error "Failed to process vote: #{e.message}"
  end

  def schedule_poll_expiration_job(poll)
    return unless poll.expires_at

    PollExpirationNotifyJob.set(wait_until: poll.expires_at).perform_later(poll.id)
    Rails.logger.debug { "🗳️  Poll expiration job scheduled for #{poll.expires_at}" }
  rescue StandardError => e
    Rails.logger.error "Failed to schedule poll expiration job: #{e.message}"
  end

  def handle_quote_post(object, object_data)
    # 引用元のURLを取得（Misskey、Fedibird、その他の実装に対応）
    quoted_url = object_data['quoteUrl'] || object_data['_misskey_quote'] || object_data['quoteUri']
    return unless quoted_url

    # 引用元の投稿を検索
    quoted_object = ActivityPubObject.find_by(ap_id: quoted_url)
    return unless quoted_object
    # こちらの投稿の引用の許可設定が認めない相手の引用は記録しない(承認の証明も通知も出さない)
    return if quoted_object.local? && QuotePolicy.new(quoted_object).for(object.actor) == 'denied'

    quote_post = QuotePost.record!(object, quoted_object)

    Rails.logger.info "💬 Quote post recorded: #{quote_post.id} quotes #{quoted_object.ap_id}"
  rescue StandardError => e
    Rails.logger.error "❌ Failed to create quote post: #{e.message}"
  end

  def extract_collection_count(collection)
    return 0 unless collection.is_a?(Hash)

    count = collection['totalItems']
    count.is_a?(Integer) && count >= 0 ? count : 0
  end
end
