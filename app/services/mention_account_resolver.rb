# frozen_string_literal: true

# 自分の投稿の本文に書かれた、まだ知らない他サーバのアカウント(@user@domain)を、WebFingerで取りに行く
# (MastodonのProcessMentionsServiceと同じく、投稿するときに取りに行く)。
# 取りに行かなければ、メンションが記録されず、相手に投稿が届かない。
# 相手のサーバへの問い合わせを伴うので、投稿を保存するトランザクションの外で、保存の前に呼ぶ。
# - 知っているアカウント、このサーバのアカウントは取りに行かない
# - 投稿者がドメインブロックしているサーバのアカウントは取りに行かない
# - 取得できなかったものは諦めて、記録に残す(本文には、書かれた文字のまま残る)
# - 書かれた表記と違う名前のアカウントが返ったときは、そのアカウントのサーバにも問い合わせて確かめる(confirmed_actor)
class MentionAccountResolver
  def initialize(author)
    @author = author
  end

  # 書かれた表記(小文字の user@domain)から、取得したアカウントを引けるハッシュを返す。
  # WebFingerが別のユーザ名やドメインを答えることがあるので、書かれた表記で引けるようにしておく
  def resolve(content)
    handles = unknown_handles(content)
    return {} if handles.empty?

    blocked = @author.domain_blocks.where(domain: handles.map(&:last).uniq).pluck(:domain)
    handles.each_with_object({}) do |(username, domain), resolved|
      next if blocked.include?(domain)

      actor = self.class.confirmed_actor(username, domain)
      if actor
        resolved[self.class.key(username, domain)] = actor
      else
        Rails.logger.warn "Could not resolve mentioned account @#{username}@#{domain}; the mention is left as plain text"
      end
    end
  end

  def self.key(username, domain)
    "#{username}@#{domain}".downcase
  end

  # 他サーバのアカウントの表記(user@domain)を取りに行き、そのアカウントを返す。このサーバのアカウントや、
  # 確かめられなかったものは nil。書かれた表記と違う名前のアカウントが返ったときは、そのアカウント自身の
  # 名前でそのサーバに問い合わせ、同じアカウントが返るときだけ採用する(MastodonのResolveAccountServiceが、
  # WebFingerのsubjectのドメインへ問い合わせ直すのと同じ確かめ)。リンクのカードの作者を引くときにも使う
  def self.confirmed_actor(username, domain)
    actor = fetch("#{username}@#{domain}")
    return nil if actor.nil? || actor.local?
    return actor if named?(actor, username, domain) || vouched_by_own_server?(actor)

    Rails.logger.warn "Account @#{username}@#{domain} resolved to #{actor.ap_id}, " \
                      "which #{actor.domain} does not confirm"
    nil
  end

  def self.named?(actor, username, domain)
    actor.username.to_s.casecmp?(username) && actor.domain.to_s.casecmp?(domain)
  end

  # 書かれたドメインのサーバは、ほかのサーバのアカウントを答えることもできる
  def self.vouched_by_own_server?(actor)
    return false if actor.username.blank? || actor.domain.blank?

    fetch("#{actor.username}@#{actor.domain}")&.ap_id == actor.ap_id
  end

  def self.fetch(acct)
    Search::RemoteResolverService.new.resolve_remote_account(acct)
  rescue StandardError => e
    Rails.logger.warn "Failed to resolve account @#{acct}: #{e.class}: #{e.message}"
    nil
  end
  private_class_method :named?, :vouched_by_own_server?, :fetch

  private

  # 本文に書かれた他サーバのアカウントのうち、まだ知らないもの([username, 小文字のdomain])。
  # 本文はクライアントが書いた文なので、プレーンテキストとして探す(保存するときと同じ)。
  # ハンドルを失ったアカウントの表記(<id>@handle.invalid)は、問い合わせる先が無いので除く
  def unknown_handles(content)
    skipped = [Rails.application.config.activitypub.domain, Actor::INVALID_HANDLE_DOMAIN]
    ActivityPubContentProcessor.mention_handles(content, html: false)
                               .select { |_username, domain| domain.present? && skipped.none? { |name| domain.casecmp?(name) } }
                               .map { |username, domain| [username, domain.downcase] }
                               .uniq { |username, domain| self.class.key(username, domain) }
                               .reject { |username, domain| Actor.find_handle(username, domain) }
  end
end
