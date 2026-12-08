# frozen_string_literal: true

# リンク先のページが fediverse:creator で名乗る作者のアカウントを引き、カードの作者として載せてよいかを決める
# (Mastodonの FetchLinkCardService#attempt_opengraph と ResolveAccountService)。
# - 載せるのは、そのアカウントの attribution_domains に、本文を返したページのホスト(か親のドメイン)があるときだけ。
#   ほかの人の名前を書いただけのページは、その人の作品として出さない
# - このサーバのアカウントでドメインが無いときは「確かめられていない作者」にする(本人にだけ missing_attribution を出す)。
#   他サーバのアカウントでドメインが無いときは、何も記録しない
# - 知っているアカウントは、問い合わせずにそのまま使う。知らない他サーバのアカウントは WebFinger で取り込み、
#   答えが名乗る表記と違えば、そのアカウントのサーバにも確かめる(MentionAccountResolver.confirmed_actor)
# - ドメインブロックしたサーバのアカウントは引かない
# - 失敗は作者なしとして扱い、カードの保存は止めない
class LinkPreviewAuthorResolver
  # 知っている他サーバのアカウントがページのドメインを載せていないとき、アクターの文書を取り直す間隔。
  # Mastodonは WebFinger から1日たったアカウントを引くときに取り直す(Account::STALE_THRESHOLD)。その2倍
  REFRESH_INTERVAL = 2.days
  # ドメインの無いユーザ名だけの表記は、このサーバのアカウントを指す(Mastodonと同じ)
  LOCAL_USERNAME_RE = /\A@?([a-z0-9_]+(?:[.-]+[a-z0-9_]+)*)\z/i
  NONE = { author_actor_id: nil, unverified_author_actor_id: nil }.freeze

  # creator: ページの fediverse:creator の値。page_host: 本文を返したページのホスト。
  # LinkPreview の author_actor_id・unverified_author_actor_id に入れる値を返す
  def self.call(creator, page_host)
    new(creator, page_host).call
  end

  def initialize(creator, page_host)
    @creator = creator.to_s.strip
    @page_host = page_host.to_s
  end

  def call
    return NONE if @creator.empty? || @page_host.empty?

    actor = find_actor
    return NONE unless actor
    return { author_actor_id: actor.id, unverified_author_actor_id: nil } if actor.can_be_attributed_from?(@page_host)
    return { author_actor_id: nil, unverified_author_actor_id: actor.id } if actor.local?

    NONE
  rescue StandardError => e
    Rails.logger.warn "Could not resolve the author #{@creator.inspect} of a page on #{@page_host}: #{e.class}: #{e.message}"
    NONE
  end

  private

  def find_actor
    username, domain = handle
    return nil if username.nil? || domain.to_s.casecmp?(Actor::INVALID_HANDLE_DOMAIN)

    local = domain.nil? || domain.casecmp?(Rails.application.config.activitypub.domain)
    return Actor.find_handle(username) if local
    return nil if blocked?(domain)

    known = Actor.find_handle(username, domain)
    # 知っているアカウントの id のサーバをブロックしていれば、文書を取り直しにも行かない
    return nil if known && on_blocked_server?(known)

    actor = known ? refreshed(known) : MentionAccountResolver.confirmed_actor(username, domain)
    # WebFingerが別のサーバのアカウントを答えたときも、そのサーバをブロックしていれば使わない(Mastodonと同じ)
    actor unless actor.nil? || on_blocked_server?(actor)
  end

  def on_blocked_server?(actor)
    actor.server_domains.any? { |name| blocked?(name) }
  end

  # [ユーザ名, ドメイン]。ドメインの無い表記はドメインを nil にする。読めない表記は nil
  def handle
    identifier = AccountIdentifier.parse_handle(@creator)
    return [identifier.username, identifier.domain] if identifier

    match = LOCAL_USERNAME_RE.match(@creator)
    [match[1], nil] if match
  end

  def blocked?(domain)
    DomainBlock.exists?(domain: DomainBlock.normalize_domain_name(domain))
  end

  # 知っている他サーバのアカウントがページのドメインを載せていなければ、文書を取り直す(ドメインを足したことを、
  # フォローしていないアカウントの Update は届けてこない)。取り直すのは REFRESH_INTERVAL に1回まで
  def refreshed(actor)
    return actor if actor.local? || actor.can_be_attributed_from?(@page_host)
    return actor unless Rails.cache.write("link_preview_author_refresh:#{actor.id}", true,
                                          expires_in: REFRESH_INTERVAL, unless_exist: true)

    ActorFetcher.new.refresh(actor)
    actor.reload
  end
end
