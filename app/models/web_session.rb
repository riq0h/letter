# frozen_string_literal: true

# Web(/login)のログイン1回分の記録。Cookieのセッションが持つsession_idと照らし合わせ、記録が
# 残っている間だけログイン中として扱う(MastodonのSessionActivationにあたる)
class WebSession < ApplicationRecord
  # 残しておくログインの数(Mastodonのmax_session_activationsは10)
  MAX_PER_ACTOR = 20
  # ログインしてから有効な期間(Mastodonのremember_forは1年)
  LIFETIME = 2.years

  belongs_to :actor

  validates :session_id, presence: true, uniqueness: true

  scope :latest, -> { order(id: :desc) }
  scope :live, -> { where(created_at: LIFETIME.ago..) }

  class << self
    # ログインを記録し、Cookieに入れるsession_idを返す。古い記録は上限まで残して消す
    def activate(actor)
      session_id = SecureRandom.hex(32)
      create!(actor: actor, session_id: session_id)
      where(actor: actor).latest.offset(MAX_PER_ACTOR).delete_all
      where(actor: actor, created_at: ...LIFETIME.ago).delete_all
      session_id
    end

    # Cookieのセッションからログイン中のユーザを求める。Cookieにユーザのidがあっても、ログインの
    # 記録が残っていなければログイン中として扱わない
    def actor_for(session)
      return nil unless session[:current_user_id]

      actor = Actor.find_by(id: session[:current_user_id], local: true)
      actor if active?(actor, session[:web_session_id])
    end

    def active?(actor, session_id)
      return false if actor.blank? || session_id.blank?

      live.exists?(actor: actor, session_id: session_id.to_s)
    end

    def deactivate(session_id)
      where(session_id: session_id.to_s).delete_all if session_id.present?
    end
  end
end
