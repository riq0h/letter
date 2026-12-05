# frozen_string_literal: true

# 他サーバの投稿(Note・Question)を1件取り込む。受信(Create)と取得(検索・返信の取り込み・ブーストの対象・
# ピン留め)で同じものを使い、どちらの経路で取り込んでも同じものが保存されるようにする
# (Mastodonも、取得した投稿を ActivityPub::Activity::Create で処理する)。
#
# 投稿と、それに付くもの(添付・メンション・ハッシュタグ・投票・引用・DMの会話)は、1つのトランザクションで保存する。
# データベースのロックで失敗したら、全体を巻き戻してやり直す。やり直しても失敗したら例外を投げ、何も残さない。
# 付くものの中身が保存できない形だったときは、その部分だけを付けずに投稿を保存する。
# ホームへの追加・ストリーミング・ジョブは、確定した後に行う(ストリーミングは after_commit、ジョブは
# enqueue_after_transaction_commit)。
#
# トランザクションの中では、他サーバへ取りに行かない(作者のアカウントは、呼び出す側が先に用意する)
class RemoteStatusImporter
  include ActivityPubVisibilityHelper
  include ActivityPubMediaHandler
  include ActivityPubConversationHandler
  include ActivityPubUtilityHelpers
  include EmojiTagProcessing
  include DatabaseLockRetryable
  include RemoteObjectBuilding

  # 取得した投稿を、届いたばかりの投稿と同じに扱う(ホームに入れ、メンションや引用を通知する)のは、
  # この時間内に投稿されたものだけ。古い投稿を取得したときに、ホームの先頭に出たり通知が出たりしないようにする
  # (Mastodonは Status::REAL_TIME_WINDOW の6時間。その2倍)
  REALTIME_WINDOW = 12.hours

  # pushed: 相手から届いた投稿(Create)なら true。投稿の時刻によらず、届いたばかりの投稿として扱う
  # (Mastodonの override_timestamps と同じ)
  def initialize(object_data, actor, relay: nil, pinned_only: false, pushed: false)
    @data = object_data
    @actor = actor
    @relay = relay
    @pinned_only = pinned_only
    @pushed = pushed
  end

  # 保存した投稿を返す。保存できなければ例外を投げる(同じidの投稿が先に保存されていたときは
  # ActiveRecord::RecordInvalid か ActiveRecord::RecordNotUnique)
  def import!
    # 絵文字は投稿ではなくサーバごとの記録なので、トランザクションの外で先に取り込む
    process_emoji_tags(@data['tag'], domain: @actor.domain.presence || extract_domain_from_uri(@data['id']))

    object = with_database_lock_retry do
      ActivityPubObject.transaction { create_with_associations }
    end

    finish_import(object)
    object
  end

  private

  def create_with_associations
    attributes = remote_object_attributes(@data, @actor)
    realtime = realtime?(attributes[:published_at])
    attributes[:relay_id] = @relay.id if @relay

    object = ActivityPubObject.create!(attributes.merge(is_pinned_only: @pinned_only))

    step(object, 'media attachments') { handle_media_attachments(object, @data) }
    step(object, 'mentions') { RemoteMentionRecorder.new(object).record(@data, notify: realtime) }
    # タグは tag に書かれたものだけを付ける(本文からは探さない)
    step(object, 'hashtags') { RemoteHashtagRecorder.new(object).record(@data) }
    step(object, 'poll') { handle_poll(object, @data) }
    step(object, 'quote') { record_quote(object, notify: realtime) }
    step(object, 'conversation') { handle_direct_message_conversation(object, @data) } if object.visibility == 'direct'
    object
  end

  # 投稿に付くものを1種類保存する。中身が保存できない形だったときは、その種類だけを巻き戻して付けない。
  # ロックの競合は投げ直し、投稿ごと巻き戻してやり直す
  def step(object, name, &)
    ActivityPubObject.transaction(requires_new: true, &)
  rescue StandardError => e
    raise if database_lock_error?(e)

    log_skipped_step(object, name, e)
  end

  def log_skipped_step(object, name, error)
    Rails.logger.error "Could not save #{name} of #{object.ap_id}: #{error.class}: #{error.message}"
    nil
  end

  def realtime?(published_at)
    @pushed || published_at.nil? || published_at >= REALTIME_WINDOW.ago
  end

  # 引用を記録する(Misskey、Fedibird、その他の実装の書き方に対応)。引用された投稿が手元にあるときだけ
  def record_quote(object, notify:)
    quoted_url = ActivityPubOrigin.value_or_id(@data['quoteUrl'] || @data['_misskey_quote'] || @data['quoteUri'])
    return unless quoted_url

    quoted_object = ActivityPubObject.find_by(ap_id: quoted_url)
    return unless quoted_object
    # こちらの投稿の引用の許可設定が認めない相手の引用は記録しない(承認の証明も通知も出さない)
    return if quoted_object.local? && QuotePolicy.new(quoted_object).for(object.actor) == 'denied'

    quote_post = QuotePost.record!(object, quoted_object, notify: notify)
    Rails.logger.info "💬 Quote post recorded: #{quote_post.id} quotes #{quoted_object.ap_id}"
  end

  # 確定した後の処理
  def finish_import(object)
    # 返信なら、返信先の返信数を増やす(MastodonのStatusも、取り込んだ経路によらず増やす)
    UpdateReplyCountJob.perform_later(object.in_reply_to_ap_id) if object.in_reply_to_ap_id.present?
    HomeFeedManager.add_status(object) if realtime?(object.published_at)
    # 添付と引用を記録した後に予約する(添付か引用のある投稿では取りに行かない)
    LinkPreviewScheduler.schedule(object, @data)

    Rails.logger.info "📝 Remote status imported: #{object.id} (#{object.ap_id})"
  end
end
