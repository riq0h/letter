# frozen_string_literal: true

# プロフィールの設定のうち、アクターの文書で他サーバに見せるもの(Mastodonの Account の also_known_as・
# attribution_domains・show_media・show_media_replies・show_featured)と、他サーバのアカウントの引っ越し先
module ActorProfileSettings
  extend ActiveSupport::Concern

  # このサーバのアカウントの別名(前のアカウントの URI)の数の上限。Mastodonは他サーバのアカウントの別名を
  # 256件まで読む(Account::ALSO_KNOWN_AS_HARD_LIMIT)。その2倍
  MAX_ALSO_KNOWN_AS = 512
  # 記事の作者として載せてよいサイトのドメインの数の上限。Mastodonは100(Account::AttributionDomains::ATTRIBUTION_DOMAINS_LIMIT)。その2倍
  MAX_ATTRIBUTION_DOMAINS = 200
  # ドメインの形(MastodonのDomainValidatorと同じ)
  MAX_DOMAIN_LENGTH = 256
  MAX_DOMAIN_LABEL_LENGTH = 63
  DOMAIN_LABEL_RE = /\A[a-z0-9-]+\z/i
  # 記事のサイトを足したときに取り直す、確かめられていない作者のカードの数の上限(新しいものから)。
  # Mastodonは1000件ずつ作者付きに移す(UpdateAccountService::PREVIEW_CARD_REATTRIBUTION_LIMIT)。その2倍
  MAX_LINK_PREVIEW_REATTRIBUTIONS = 2_000

  included do
    # どちらも JSON の配列で持つ(空でも「[]」。列は NULL を許さない)
    attribute :also_known_as, :json, default: -> { [] }
    attribute :attribution_domains, :json, default: -> { [] }

    # 他サーバのアカウントの引っ越し先(letterが確かめたもの)
    belongs_to :moved_to_actor, class_name: 'Actor', optional: true
    has_many :moved_from_actors, class_name: 'Actor', foreign_key: :moved_to_actor_id, dependent: :nullify,
                                 inverse_of: :moved_to_actor
    # このアカウントを作者とするリンクプレビュー(確かめたもの・確かめられていないもの)。アカウントを消したら作者を空にする
    has_many :authored_link_previews, class_name: 'LinkPreview', foreign_key: :author_actor_id, dependent: :nullify,
                                      inverse_of: :author_actor
    has_many :unverified_authored_link_previews, class_name: 'LinkPreview', foreign_key: :unverified_author_actor_id,
                                                 dependent: :nullify, inverse_of: :unverified_author_actor

    normalizes :also_known_as, with: ->(uris) { Array(uris).filter_map { |uri| uri.to_s.strip.presence }.uniq }, apply_to_nil: true
    # 「https://」や「*.」を付けて書かれても、ドメインだけにする(Mastodonと同じ)
    normalizes :attribution_domains, with: lambda { |domains|
      Array(domains).filter_map do |domain|
        domain.to_s.strip.downcase.delete_prefix('http://').delete_prefix('https://').delete_prefix('*.').chomp('/').presence
      end.uniq
    }, apply_to_nil: true

    validate :also_known_as_must_be_accounts, if: -> { local? && will_save_change_to_also_known_as? }
    validate :attribution_domains_must_be_domains, if: -> { local? && will_save_change_to_attribution_domains? }
    after_update_commit :refetch_unverified_link_previews, if: -> { local? && saved_change_to_attribution_domains? }
  end

  # host のページ(か、host の親のドメインのページ)の作者として、このアカウントを載せてよいか
  # (Mastodonの Account#can_be_attributed_from?)。親のドメインは最上位まで含める。
  # どちらも小文字にし、国際化ドメイン名はPunycodeにそろえて比べる
  def can_be_attributed_from?(host)
    name = DomainBlock.normalize_domain_name(host)
    return false if name.blank?

    labels = name.split('.')
    variants = labels.each_index.map { |index| labels[index..].join('.') }
    variants.intersect?(attribution_domains.map { |domain| DomainBlock.normalize_domain_name(domain) })
  end

  private

  # 記事のサイトを足したら、このアカウントを名乗るのにドメインが載っていなかったカードを取り直し、作者を決め直す
  # (Mastodonの UpdateAccountService#process_attribution_domains)。カードの url は投稿に書かれた URL で、
  # 本文を返したホストは持っていないので、その場で移さずに取り直して、本文を返したホストで照合する
  def refetch_unverified_link_previews
    before, after = saved_change_to_attribution_domains
    return if (Array(after) - Array(before)).empty?

    urls = unverified_authored_link_previews.order(id: :desc).limit(MAX_LINK_PREVIEW_REATTRIBUTIONS).pluck(:url)
    jobs = urls.map do |url|
      FetchLinkPreviewJob.new(url, nil, force: true).tap { |job| job.priority = LinkPreviewScheduler::DISPLAY_PRIORITY }
    end
    ActiveJob.perform_all_later(jobs) if jobs.any?
  rescue StandardError => e
    Rails.logger.warn "Could not schedule refetching the link previews of #{id}: #{e.class}: #{e.message}"
  end

  # 別名は、http(s) の URI で、このアカウント自身でないもの
  def also_known_as_must_be_accounts
    return errors.add(:also_known_as, :too_long, count: MAX_ALSO_KNOWN_AS) if also_known_as.size > MAX_ALSO_KNOWN_AS

    invalid = also_known_as.reject { |uri| ActivityPubOrigin.host_of(uri).present? && uri != ap_id }
    errors.add(:also_known_as, :invalid) if invalid.any?
  end

  def attribution_domains_must_be_domains
    return errors.add(:attribution_domains, :too_long, count: MAX_ATTRIBUTION_DOMAINS) if attribution_domains.size > MAX_ATTRIBUTION_DOMAINS

    errors.add(:attribution_domains, :invalid) unless attribution_domains.all? { |domain| domain_name?(domain) }
  end

  def domain_name?(value)
    host = Addressable::URI.new(host: value).normalized_host
    host.present? && host.size < MAX_DOMAIN_LENGTH &&
      host.split('.', -1).all? { |label| label.size.between?(1, MAX_DOMAIN_LABEL_LENGTH) && DOMAIN_LABEL_RE.match?(label) }
  rescue Addressable::URI::InvalidURIError, ArgumentError
    false
  end
end
