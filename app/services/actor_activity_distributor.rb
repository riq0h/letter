# frozen_string_literal: true

class ActorActivityDistributor
  # 変わったら他サーバへUpdateを配る列。どれもActorSerializerの出力に載る
  PROFILE_ATTRIBUTES = %w[display_name note discoverable indexable manually_approves_followers fields actor_type].freeze

  def initialize(actor)
    @actor = actor
  end

  def follow!(target_actor_or_uri)
    target_actor = resolve_target_actor(target_actor_or_uri)
    return nil unless target_actor

    Follow.create!(actor: actor, target_actor: target_actor)
  end

  def unfollow!(target_actor_or_uri)
    target_actor = resolve_target_actor(target_actor_or_uri)
    return unless target_actor

    follow = actor.follows.find_by(target_actor: target_actor)
    follow&.unfollow!
  end

  def should_distribute_profile_update?
    return false unless actor.local?
    return false unless actor.saved_changes.keys.intersect?(PROFILE_ATTRIBUTES)

    true
  end

  # 1回の保存でアバター・ヘッダー・自己紹介などをまとめて変えても、配るUpdateは1回になる
  # (SendProfileUpdateJob.enqueue_debounced)
  def distribute_profile_update
    return unless should_distribute_profile_update?

    Rails.logger.info "👤 Distributing profile update for #{actor.username}"
    SendProfileUpdateJob.enqueue_debounced(actor.id)
  end

  # 画像変更時に直接呼び出すメソッド
  def distribute_profile_update_for_image_change
    return unless actor.local?

    Rails.logger.info "👤 Distributing profile update for image change for #{actor.username}"
    SendProfileUpdateJob.enqueue_debounced(actor.id)
  end

  private

  attr_reader :actor

  def resolve_target_actor(target_actor_or_uri)
    case target_actor_or_uri
    when Actor
      target_actor_or_uri
    when String
      Actor.find_by(ap_id: target_actor_or_uri) || resolve_remote_actor(target_actor_or_uri)
    end
  end

  def resolve_remote_actor(uri)
    resolver = Search::RemoteResolverService.new
    resolver.resolve_remote_account(uri)
  rescue StandardError => e
    Rails.logger.error "Failed to resolve remote actor #{uri}: #{e.message}"
    nil
  end
end
