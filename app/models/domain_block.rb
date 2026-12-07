# frozen_string_literal: true

class DomainBlock < ApplicationRecord
  belongs_to :actor

  validates :domain, presence: true, uniqueness: { scope: :actor_id }
  # 最上位のラベルは、英字か、Punycodeにした国際化ドメイン名(xn--)
  validates :domain, format: { with: /\A[a-z0-9.-]+\.(?:[a-z]{2,}|xn--[a-z0-9-]+)\z/i }
  validate :cannot_block_local_domain
  validate :cannot_block_invalid_handle_domain

  before_validation :normalize_domain
  # そのドメインのアカウントとのフォロー関係は、ブロックを保存した後でジョブが外す
  # (相手のサーバへの送信を伴うので、Mastodonと同じく非同期に行う)
  after_create_commit -> { AfterDomainBlockJob.perform_later(actor_id, domain) }

  scope :for_domain, ->(domain) { where(domain: domain) }

  # 前後の空白を除いて小文字にし、国際化ドメイン名はPunycode(xn--)にする(MastodonのDomainNormalizableと同じ)。
  # アカウントのドメインはURLのホストから取るのでPunycodeで記録されていて、それと同じ形でないと一致しない
  def self.normalize_domain_name(domain)
    name = domain.to_s.strip.downcase
    return name if name.empty? || name.ascii_only?

    Addressable::IDNA.to_ascii(name)
  rescue StandardError
    name
  end

  private

  def normalize_domain
    self.domain = self.class.normalize_domain_name(domain) if domain.present?
  end

  def cannot_block_local_domain
    local_domain = Rails.application.config.activitypub.domain
    return unless domain == local_domain

    errors.add(:domain, 'cannot block your own domain')
  end

  # ハンドルを失ったアカウントのドメインは、どのサーバのものでもないのでブロックできない
  def cannot_block_invalid_handle_domain
    return unless domain == Actor::INVALID_HANDLE_DOMAIN

    errors.add(:domain, 'cannot block the domain of invalid handles')
  end
end
