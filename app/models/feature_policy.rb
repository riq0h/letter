# frozen_string_literal: true

# このサーバのアカウントを、他サーバの人が自分のコレクション(Mastodon 4.6のCollections、FEP-7aa9)に
# 載せてよいか。連合に出す interactionPolicy.canFeature と、届いた依頼(FeatureRequest)への答えの
# 両方をここで決める。
#
# 規則は、Mastodonが自分の利用者に使うもの(Account#featureable_by?)と同じ。見つけてもらってよい設定
# (discoverable)でなければ誰も載せられない。その設定で、フォローが承認制でなければ誰でも、承認制なら
# フォロワーだけが載せられる。手動の承認は持たない
class FeaturePolicy
  def initialize(actor)
    @actor = actor
  end

  # アクターの文書に出すinteractionPolicy。Mastodonは、この方針を出していないアカウントを
  # 載せられないものとして扱う
  def to_interaction_policy
    { 'canFeature' => { 'automaticApproval' => [audience_uri] } }
  end

  # otherのコレクションに載ってよいか。どちらかが相手をブロックしていれば載らない(MastodonのAccountPolicy#feature?)。
  # 相手のドメインをブロックしているときも載らない
  def allows?(other)
    return false if other.nil? || blocked?(other)
    return false unless @actor.discoverable?

    !@actor.manually_approves_followers? || other.id == @actor.id || followed_by?(other)
  end

  private

  def audience_uri
    if !@actor.discoverable?
      @actor.ap_id
    elsif @actor.manually_approves_followers?
      @actor.followers_url
    else
      QuotePolicy::PUBLIC_COLLECTION
    end
  end

  def followed_by?(other)
    other.follows.accepted.exists?(target_actor: @actor)
  end

  def blocked?(other)
    @actor.blocking?(other) || @actor.blocked_by?(other) || @actor.domain_blocking?(other.domain)
  end
end
