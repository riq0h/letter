# frozen_string_literal: true

# 自分の投稿を作る。APIからの投稿と、予約投稿の公開の両方がここを通る
# (MastodonのPostStatusServiceにあたる)。
# 受け取るのは、Mastodon APIの投稿のパラメータ(status・text・spoiler_text・in_reply_to_id・sensitive・
# visibility・language・quote_approval_policy・media_ids・poll)と、引用する投稿。
# 保存できない内容(返信先が見つからない、載せられない添付があるなど)なら ActiveRecord::RecordInvalid を上げる
class StatusCreationService
  include DatabaseLockRetryable

  # 返信先が見つからないときの理由(Mastodonの statuses.errors.in_reply_not_found と同じ文)
  REPLY_NOT_FOUND = 'The post you are trying to reply to does not appear to exist.'

  def initialize(actor, options, quoted_status: nil)
    @actor = actor
    @options = options.to_h.with_indifferent_access
    @quoted_status = quoted_status
  end

  # ブロックを渡すと、投稿の保存と同じトランザクションの最初に実行する。
  # ブロックが偽を返したら、何も作らずに nil を返す
  def call(&)
    # 本文に書かれた、まだ知らない他サーバのアカウントは、保存のトランザクションの前に取りに行く
    # (MastodonのProcessMentionsServiceと同じ)。トランザクションの中では相手のサーバへ問い合わせない
    @resolved_mention_actors = MentionAccountResolver.new(@actor).resolve(content)
    # idは先に決めておく。ロックで巻き戻して保存し直すときも同じidになる
    status = create(Letter::Snowflake.generate, &)
    return unless status

    # ホームのタイムラインは別のデータベースなので、確定した後に足す
    HomeFeedManager.add_status(status)
    status
  end

  private

  def create(id)
    with_database_lock_retry do
      ActiveRecord::Base.transaction do
        next if block_given? && !yield

        status = build_status(id)
        assign_reply_target(status)
        attach_media(status)
        status.save!
        QuotePost.record!(status, @quoted_status) if @quoted_status
        create_poll(status)
        link_direct_conversation(status)
        status
      end
    end
  end

  # 公開範囲と閲覧注意は、指定が無ければユーザの既定の設定(MastodonのPostStatusServiceと同じ)
  def build_status(id)
    visibility = @options[:visibility].presence || @actor.setting('posting:default:visibility').presence || 'public'

    ActivityPubObject.new(
      id: id,
      actor: @actor,
      object_type: 'Note',
      content: content,
      # 本文はクライアントが書いた文(プレーンテキスト)
      content_from_client: true,
      summary: @options[:spoiler_text],
      sensitive: requested_sensitive,
      visibility: visibility,
      # 選ばれた言語は、言語のタグに見えるときだけ使う。使えなければ空にし、モデルが既定の言語で補う
      language: ActivityPubLanguage.from_client(@options[:language]),
      published_at: Time.current,
      local: true,
      quote_policy: QuotePolicy.setting_for(visibility, requested_quote_policy),
      resolved_mention_actors: @resolved_mention_actors
    )
  end

  def content
    @options[:status].presence || @options[:text]
  end

  # in_reply_to_idは投稿のID(Mastodon API)なので、返信先の投稿のURIにして保存する。返信先が見つからなければ
  # 投稿しない(予約投稿の公開までに返信先が消えたときも。MastodonのPublishScheduledStatusWorkerと同じ)
  def assign_reply_target(status)
    reply_id = @options[:in_reply_to_id].to_s
    return if reply_id.blank?

    status.in_reply_to_ap_id = ActivityPubObject.where(id: reply_id, object_type: %w[Note Question]).pick(:ap_id)
    reject!(status, REPLY_NOT_FOUND) if status.in_reply_to_ap_id.nil?
  end

  def requested_sensitive
    sensitive = ActiveModel::Type::Boolean.new.cast(@options[:sensitive])
    sensitive.nil? ? @actor.setting('posting:default:sensitive') : sensitive
  end

  # 指定がなければユーザの既定の設定
  def requested_quote_policy
    @options[:quote_approval_policy].presence || @actor.setting('posting:default:quote_policy')
  end

  # 載せられるのは、まだどの投稿にも付いていない、処理の終わった自分の添付だけ。載せられないものが
  # 1つでもあれば投稿しない。載せる順は、クライアントが指定した順(MastodonのPostStatusServiceと同じ)
  def attach_media(status)
    media = MediaAttachment.for_new_status!(@actor, @options[:media_ids])
    return if media.empty?

    status.media_attachments = media
    status.ordered_media_attachment_ids = media.map(&:id)
  rescue MediaAttachment::Unattachable => e
    reject!(status, e.message)
  end

  def create_poll(status)
    poll_options = @options[:poll]
    return if poll_options.blank?
    return if PollCreationService.create_for_status(status, poll_options.to_h.deep_symbolize_keys)

    reject!(status, 'Poll is invalid')
  end

  # 保存できない理由を残して、トランザクションごと巻き戻す
  def reject!(status, message)
    status.errors.add(:base, message)
    raise ActiveRecord::RecordInvalid, status
  end

  # DMは、メンションした相手との会話(/api/v1/conversations)に入れる
  def link_direct_conversation(status)
    return unless status.visibility == 'direct'

    conversation = Conversation.find_or_create_for_actors(([@actor] + status.mentioned_actors.to_a).uniq)
    status.update!(conversation: conversation)
    conversation.update_last_status!(status)
  end
end
