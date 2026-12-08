# frozen_string_literal: true

# 通知を受け取る人の方針(NotificationPolicy)に照らして、通知を受け取る(:accept)・絞り込む(:filter)・
# 作らない(:drop)を決める。Mastodonの NotifyService の DropCondition・FilterCondition のうち、方針による判定と同じ:
# - 方針を見るのは、メンション・ブースト・フォロー・フォローリクエスト・お気に入り・引用・コレクションに
#   載ったことの通知だけ
# - リクエストを受け入れた相手(NotificationPermission)の通知は、いつも受け取る
# - 当たる方針のどれかが drop なら作らず、そうでなくどれかが filter なら絞り込む
# - 新しいアカウント・非公開のメンション・bot の方針は、フォローしている相手には当てない
# 制限されたアカウント(Mastodonでサーバの管理者が制限した相手)は letter に無いので、その方針に当たる相手はいない
class NotificationScreening
  FILTERABLE_TYPES = %w[mention reblog follow follow_request favourite quote added_to_collection].freeze
  # 新しいアカウントと見る期間、フォローされてから日が浅いと見る期間。クライアントが設定の説明に日数を
  # 書いているので、Mastodonと同じ値にする
  NEW_ACCOUNT_THRESHOLD = 30.days
  NEW_FOLLOWER_THRESHOLD = 3.days
  # 非公開のメンションが、受け取る人の投稿への返信かを調べるときに、返信先をたどる段数(Mastodonは100。その2倍)
  REPLY_CHAIN_DEPTH = 200
  BOT_ACTOR_TYPES = %w[Service Application].freeze

  def initialize(recipient:, sender:, type:, status: nil)
    @recipient = recipient
    @sender = sender
    @type = type.to_s
    @status = status
  end

  def verdict
    return :accept unless FILTERABLE_TYPES.include?(@type)
    return :accept if @sender.nil? || @sender == @recipient

    policy = NotificationPolicy.of(@recipient)
    return :accept if policy.accept_all?
    return :accept if NotificationPermission.exists?(account: @recipient, from_account: @sender)

    actions = NotificationPolicy::SENDER_KINDS.filter_map do |kind|
      action = policy.public_send(:"for_#{kind}")
      action if action != 'accept' && send(:"#{kind}?")
    end
    return :drop if actions.include?('drop')

    actions.include?('filter') ? :filter : :accept
  end

  private

  def not_following?
    return @not_following if defined?(@not_following)

    @not_following = !@recipient.following.exists?(@sender.id)
  end

  # フォロワーでないか、フォローされてから日が浅い
  def not_followers?
    follow = Follow.find_by(actor: @sender, target_actor: @recipient, accepted: true)
    follow.nil? || follow.created_at > NEW_FOLLOWER_THRESHOLD.ago
  end

  def new_accounts?
    @sender.account_created_at > NEW_ACCOUNT_THRESHOLD.ago && not_following?
  end

  # 非公開(direct)のメンションで、受け取る人が送った非公開の投稿への返信ではないもの
  def private_mentions?
    @type == 'mention' && @status&.visibility == 'direct' && not_following? && !response_to_recipient?
  end

  def limited_accounts?
    false
  end

  def bots?
    BOT_ACTOR_TYPES.include?(@sender.actor_type) && not_following?
  end

  # 返信先をたどり、受け取る人が送り主をメンションした非公開の投稿があるか。Mastodonと同じく、たどるのは
  # 送り主へのメンションがある投稿(直接の返信先か、受け取る人の投稿)に行き着くまで
  def response_to_recipient?
    parent_uri = @status.in_reply_to_ap_id
    seen = Set.new

    (0..REPLY_CHAIN_DEPTH).each do |depth|
      break if parent_uri.blank? || !seen.add?(parent_uri)

      parent = ActivityPubObject.find_by(ap_id: parent_uri)
      break unless parent

      by_recipient = parent.actor_id == @recipient.id
      mentions_sender = (depth.zero? || by_recipient) && parent.mentions.exists?(actor_id: @sender.id)
      return by_recipient && parent.visibility == 'direct' if mentions_sender

      parent_uri = parent.in_reply_to_ap_id
    end
    false
  end
end
