# frozen_string_literal: true

# 自分のアカウントのプロフィールの更新(Update)を届ける先(MastodonのAccountReachFinderと同じ)。
# フォロワーのサーバのほか、こちらのアカウントを最近知ったはずのサーバ(最近の投稿でメンションした相手、
# 最近フォローした・フォローを申し込んだ相手)と、購読しているリレーへも届ける。フォロワーにしか送らないと、
# 返信などでやり取りしただけの相手のサーバに、古い表示名やアバターが残る
class AccountReachFinder
  # 「最近」の範囲と件数の上限。Mastodonは2日・投稿200件・宛先2000件。方針どおり約2倍
  RECENT_PERIOD = 4.days
  STATUS_LIMIT = 400
  RECENT_LIMIT = 4_000

  def initialize(actor)
    @actor = actor
  end

  def inboxes
    (followers_inboxes + recently_mentioned_inboxes + recently_followed_inboxes + relay_inboxes).uniq
  end

  private

  def followers_inboxes
    Actor.delivery_inboxes(@actor.followers)
  end

  # 最近の投稿(公開範囲によらない)でメンションした相手
  def recently_mentioned_inboxes
    recent_statuses = @actor.objects.where(local: true, object_type: %w[Note Question], published_at: cutoff..)
                            .order(published_at: :desc).limit(STATUS_LIMIT).select(:id)
    mentioned = Actor.where(id: Mention.where(object_id: recent_statuses).select(:actor_id))
    Actor.delivery_inboxes(mentioned).first(RECENT_LIMIT)
  end

  # 最近フォローした相手と、フォローを申し込んで承認を待っている相手
  def recently_followed_inboxes
    followed = Actor.where(id: @actor.follows.where(created_at: cutoff..).select(:target_actor_id))
    Actor.delivery_inboxes(followed).first(RECENT_LIMIT)
  end

  def relay_inboxes
    Relay.enabled.pluck(:inbox_url)
  end

  def cutoff
    @cutoff ||= RECENT_PERIOD.ago
  end
end
