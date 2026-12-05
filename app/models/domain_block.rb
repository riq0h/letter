# frozen_string_literal: true

class DomainBlock < ApplicationRecord
  belongs_to :actor

  validates :domain, presence: true, uniqueness: { scope: :actor_id }
  validates :domain, format: { with: /\A[a-z0-9.-]+\.[a-z]{2,}\z/i }
  validate :cannot_block_local_domain

  before_validation :normalize_domain
  # そのドメインのアカウントとのフォロー関係は、ブロックを保存した後でジョブが外す
  # (相手のサーバへの送信を伴うので、Mastodonと同じく非同期に行う)
  after_create_commit -> { AfterDomainBlockJob.perform_later(actor_id, domain) }

  scope :for_domain, ->(domain) { where(domain: domain) }

  private

  def normalize_domain
    self.domain = domain.strip.downcase if domain.present?
  end

  def cannot_block_local_domain
    local_domain = Rails.application.config.activitypub.domain
    return unless domain == local_domain

    errors.add(:domain, 'cannot block your own domain')
  end
end
