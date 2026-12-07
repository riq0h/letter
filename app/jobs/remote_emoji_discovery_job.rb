# frozen_string_literal: true

# 他サーバの絵文字の一覧を読み、まだ知らない絵文字を記録する(管理画面からの手動の操作)。
# ドメインを指定しないときは、知っているすべてのサーバを名前の順に少しずつ回る。1つのジョブが問い合わせるのは
# DOMAINS_PER_JOB 個までで、続きは次のジョブに渡す。並行しては走らせず、ジョブの合間にほかのジョブが走れる。
# 回り終えるまでの時間では打ち切らず、1回の操作で新しく記録する絵文字の数で区切る
class RemoteEmojiDiscoveryJob < ApplicationJob
  queue_as :pull

  DOMAINS_PER_JOB = 5
  # 次に回るサーバを探すときに、一度に読むドメインの数
  DOMAIN_PAGE_SIZE = 50
  # すべてのサーバを回るときに、1つのサーバから読む絵文字の数と、1回の操作で新しく記録する絵文字の数の上限
  SWEEP_EMOJIS_PER_DOMAIN = 2_000
  SWEEP_MAX_NEW_EMOJIS = 20_000
  # すべてのサーバを回っている間の印。回っている間は、次の操作を受け付けない(ConfigController)
  SWEEP_KEY = 'remote_emoji_discovery:sweep'
  SWEEP_KEY_TTL = 6.hours

  limits_concurrency to: 1, key: 'remote_emoji_discovery', duration: 1.hour

  class << self
    # すべてのサーバを回り始め、積んだジョブを返す。回っている最中なら何もせず nil を返す
    def start_sweep
      return nil unless Rails.cache.write(SWEEP_KEY, true, expires_in: SWEEP_KEY_TTL, unless_exist: true)

      perform_later
    end
  end

  # domain があればそのサーバだけ。無ければ、名前が after より後のサーバを順に回る。created はここまでに記録した数
  def perform(domain = nil, after: nil, created: 0)
    return RemoteEmojiDiscoveryService.new.discover_from_domain(domain) if domain.present?

    sweep(after, created)
  end

  private

  def sweep(after, created)
    domains = next_domains(after)
    domains.each do |domain|
      remaining = SWEEP_MAX_NEW_EMOJIS - created
      break if remaining <= 0

      created += RemoteEmojiDiscoveryService.new.discover_from_domain(domain, limit: [remaining, SWEEP_EMOJIS_PER_DOMAIN].min)
    end

    if domains.size < DOMAINS_PER_JOB || created >= SWEEP_MAX_NEW_EMOJIS
      Rails.cache.delete(SWEEP_KEY)
      Rails.logger.info "RemoteEmojiDiscoveryJob: finished, #{created} new emojis"
    else
      Rails.cache.write(SWEEP_KEY, true, expires_in: SWEEP_KEY_TTL)
      self.class.perform_later(nil, after: domains.last, created: created)
    end
  end

  # 配送を止めているサーバ(応答しないサーバ)と、ドメインブロックしたサーバには問い合わせない
  def next_domains(after)
    domains = []
    loop do
      page = domain_page(after)
      page.each do |domain|
        domains << domain unless UnavailableServer.unavailable?(domain)
        break if domains.size >= DOMAINS_PER_JOB
      end
      break if domains.size >= DOMAINS_PER_JOB || page.size < DOMAIN_PAGE_SIZE

      after = page.last
    end
    domains
  end

  def domain_page(after)
    scope = Actor.where(local: false).where.not(domain: [nil, '', Actor::INVALID_HANDLE_DOMAIN])
                 .where.not(domain: DomainBlock.select(:domain))
    scope = scope.where('actors.domain > ?', after) if after.present?
    scope.distinct.order(:domain).limit(DOMAIN_PAGE_SIZE).pluck(:domain)
  end
end
