# frozen_string_literal: true

class UserTimelineQuery
  def initialize(user)
    @user = user
  end

  # replies: false なら、ホームの返信の規則を掛けない(リストは返信をリストの設定で絞る)
  def apply(query, replies: true)
    query = exclude_hidden_authors(query)
    query = exclude_direct_messages(query)
    replies ? exclude_unwanted_replies(query) : query
  end

  # relationの持ち主(actor_id。actorsを結合しておくこと)が、ブロック・ミュート・ドメインブロックした相手のものを除く。
  # ブーストなら、ブーストした人で除く
  def exclude_hidden_authors(relation)
    relation = exclude_blocked_users(relation)
    relation = exclude_muted_users(relation)
    exclude_domain_blocked_users(relation)
  end

  # ブーストのうち、元の投稿の作者をブロック・ミュート・ドメインブロックしているものを除く
  # (MastodonのFeedManager#filter_from_homeとAccountStatusesFilterと同じ)。relationはobjectsを結合しておくこと
  def exclude_hidden_reblogs(relation)
    hidden_ids = blocked_actor_ids + muted_actor_ids
    relation = relation.where.not(objects: { actor_id: hidden_ids }) if hidden_ids.any?
    return relation unless blocked_domains.any?

    relation.where.not(objects: { actor_id: Actor.on_domains(blocked_domains).select(:id) })
  end

  # 読み込み済みの投稿の作者を、ブロック・ミュート・ドメインブロックで隠すか
  def hidden_author?(actor)
    return false unless actor

    blocked_actor_ids.include?(actor.id) || muted_actor_ids.include?(actor.id) || actor.server_domains.intersect?(blocked_domains)
  end

  private

  attr_reader :user

  def blocked_actor_ids
    @blocked_actor_ids ||= user.blocked_actors.pluck(:id)
  end

  def muted_actor_ids
    @muted_actor_ids ||= user.muted_actors.pluck(:id)
  end

  def blocked_domains
    # ハンドルを失ったアカウントのドメインは、ブロックがあっても誰にも当てない(Actor#server_domains と同じ)
    @blocked_domains ||= user.domain_blocks.pluck(:domain) - [Actor::INVALID_HANDLE_DOMAIN]
  end

  def followed_actor_ids
    @followed_actor_ids ||= user.followed_actors.pluck(:id) + [user.id]
  end

  def exclude_blocked_users(query)
    return query unless blocked_actor_ids.any?

    query.where.not(actor_id: blocked_actor_ids)
  end

  def exclude_muted_users(query)
    return query unless muted_actor_ids.any?

    query.where.not(actor_id: muted_actor_ids)
  end

  def exclude_domain_blocked_users(query)
    return query unless blocked_domains.any?

    # ハンドルのドメインと、それと違うときの id のホスト(server_host)のどちらもブロックしていないもの
    query.where(
      '(actors.domain IS NULL OR actors.domain NOT IN (:domains)) AND ' \
      '(actors.server_host IS NULL OR actors.server_host NOT IN (:domains))',
      domains: blocked_domains
    )
  end

  def exclude_direct_messages(query)
    # DMは表示しない
    query.where.not(visibility: 'direct')
  end

  # リプライではない投稿は全て表示する。リプライは、次のどちらかなら表示する
  # (MastodonのFeedManager#filter_from_homeの規則に、自分宛のメンションを加えたもの)
  # 1. 自分宛のメンションがある
  # 2. 返信先の投稿の作者が、自分か、自分がフォローしている人
  # 返信先の投稿が手元に無いリプライは2.に当たらないので、1.でなければ除く
  # (Mastodonも、返信先を解決できないリプライを除く)
  def exclude_unwanted_replies(query)
    query.where(
      '(objects.in_reply_to_ap_id IS NULL) OR ' \
      '(objects.id IN (SELECT object_id FROM mentions WHERE actor_id = ?)) OR ' \
      '(EXISTS (SELECT 1 FROM objects r WHERE r.ap_id = objects.in_reply_to_ap_id AND r.actor_id IN (?)))',
      user.id,
      followed_actor_ids
    )
  end
end
