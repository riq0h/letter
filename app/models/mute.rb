# frozen_string_literal: true

class Mute < ApplicationRecord
  include ApIdGeneration
  include SelfReferenceValidation

  belongs_to :actor, class_name: 'Actor'
  belongs_to :target_actor, class_name: 'Actor'

  validates :actor_id, uniqueness: { scope: :target_actor_id }
  validates :ap_id, presence: true, uniqueness: true

  # 期限(expires_at)は無期限ならNULL。期限を過ぎたミュートは、消す前でも効かせない
  scope :active, -> { where(expires_at: nil).or(where('mutes.expires_at > ?', Time.current)) }
  scope :expired, -> { where(mutes: { expires_at: ..Time.current }) }
end
