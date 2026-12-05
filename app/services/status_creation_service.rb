# frozen_string_literal: true

# 自分の投稿を作る。APIからの投稿と、予約投稿の公開の両方がここを通る
# (MastodonのPostStatusServiceにあたる)。
# 受け取るのは、Mastodon APIの投稿のパラメータ(status・text・spoiler_text・in_reply_to_id・sensitive・
# visibility・language・quote_approval_policy・media_ids・poll)と、引用する投稿。
# 保存できない内容なら ActiveRecord::RecordInvalid を上げる
class StatusCreationService
  include DatabaseLockRetryable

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
        attach_media(status)
        status.save!
        QuotePost.record!(status, @quoted_status) if @quoted_status
        create_poll(status)
        link_direct_conversation(status)
        status
      end
    end
  end

  def build_status(id)
    visibility = @options[:visibility].presence || 'public'

    ActivityPubObject.new(
      id: id,
      actor: @actor,
      object_type: 'Note',
      content: content,
      summary: @options[:spoiler_text],
      sensitive: @options[:sensitive],
      visibility: visibility,
      # 選ばれた言語は、言語のタグに見えるときだけ使う。使えなければ空にし、モデルが既定の言語で補う
      language: ActivityPubLanguage.from_client(@options[:language]),
      in_reply_to_ap_id: reply_target_ap_id,
      published_at: Time.current,
      local: true,
      quote_policy: QuotePolicy.setting_for(visibility, requested_quote_policy),
      resolved_mention_actors: @resolved_mention_actors
    )
  end

  def content
    @options[:status].presence || @options[:text]
  end

  # in_reply_to_idは投稿のID(Mastodon API)なので、返信先の投稿のURIにして保存する
  def reply_target_ap_id
    reply_id = @options[:in_reply_to_id].to_s
    return if reply_id.blank?
    return reply_id if reply_id.start_with?('http')

    ActivityPubObject.find_by(id: reply_id)&.ap_id
  end

  # 指定がなければユーザの既定の設定
  def requested_quote_policy
    @options[:quote_approval_policy].presence || @actor.setting('posting:default:quote_policy')
  end

  # 載せられるのは、まだどの投稿にも付いていない、処理の終わった自分の添付だけ。
  # 載せる順は、クライアントが指定した順(MastodonのPostStatusServiceと同じ)
  def attach_media(status)
    media_ids = Array(@options[:media_ids]).filter_map { |media_id| Integer(media_id, exception: false) }
    return if media_ids.empty?

    media_attachments = @actor.media_attachments.where(id: media_ids, object_id: nil, processed: true)
    status.media_attachments = media_attachments
    status.ordered_media_attachment_ids = media_ids & media_attachments.map(&:id)
  end

  def create_poll(status)
    poll_options = @options[:poll]
    return if poll_options.blank?
    return if PollCreationService.create_for_status(status, poll_options.to_h.deep_symbolize_keys)

    status.errors.add(:base, 'Poll is invalid')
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
