# frozen_string_literal: true

# 自分の投稿の活動(Create・Update・Delete)を届けるinboxを決める(MastodonのStatusReachFinderと同じ)。
# - メンションした相手と、引用した投稿の作者には、公開範囲によらず届ける
# - 公開・未収載の投稿は、返信先の投稿の作者と、その投稿をブースト・お気に入り・引用・返信した相手にも届ける。
#   フォローしていない相手のサーバにも投稿の写しがあるので、編集や削除が届かなければ古い内容が残る
# - DM以外は、フォロワーに届ける。公開の投稿は、購読しているリレーにも届ける
# 共有inboxがあればそれを使い、同じinboxは1回にまとめる。
# unsafe: true(削除)のときは、公開範囲によらず反応した相手にも届け、凍結したアカウントも外さない。
# 消したはずの投稿が、相手のサーバに残らないようにする
class StatusReachFinder
  def initialize(status, unsafe: false)
    @status = status
    @unsafe = unsafe
  end

  def inboxes
    (reached_actor_inboxes + follower_inboxes + relay_inboxes).compact.uniq
  end

  private

  def reached_actor_inboxes
    actor_ids = reached_actor_ids
    actor_ids.empty? ? [] : inboxes_for(Actor.where(id: actor_ids))
  end

  def reached_actor_ids
    actor_ids = [replied_to_actor_id] + quoted_actor_ids + mentioned_actor_ids
    actor_ids += interacting_actor_ids if distributable? || @unsafe
    actor_ids.compact.uniq
  end

  def replied_to_actor_id
    return unless distributable? && @status.in_reply_to_ap_id.present?

    ActivityPubObject.where(ap_id: @status.in_reply_to_ap_id).pick(:actor_id)
  end

  def quoted_actor_ids
    ActivityPubObject.where(id: @status.quote_posts.select(:quoted_object_id)).pluck(:actor_id)
  end

  def mentioned_actor_ids
    @status.mentions.pluck(:actor_id)
  end

  # ブースト・お気に入り・引用・返信した相手。投稿を見られる範囲の外から反応されることもあるので、
  # 公開・未収載の投稿と、削除のときだけ使う
  def interacting_actor_ids
    @status.reblogs.pluck(:actor_id) +
      @status.favourites.pluck(:actor_id) +
      @status.quotes_of_this.pluck(:actor_id) +
      ActivityPubObject.where(in_reply_to_ap_id: @status.ap_id).pluck(:actor_id)
  end

  def follower_inboxes
    return [] if @status.visibility == 'direct'

    inboxes_for(@status.actor.followers)
  end

  # 公開の投稿は購読しているリレーにも送る。投稿の活動そのものを送り、リレーがほかの購読者へ中継する
  def relay_inboxes
    @status.visibility == 'public' ? Relay.enabled.pluck(:inbox_url) : []
  end

  def distributable?
    @status.publicly_accessible?
  end

  def inboxes_for(scope)
    scope = scope.where(suspended: [false, nil]) unless @unsafe
    Actor.delivery_inboxes(scope)
  end
end
