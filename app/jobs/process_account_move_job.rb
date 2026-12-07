# frozen_string_literal: true

# 他サーバのアカウントの引っ越し(Move)を処理する(Mastodonと同じ)。
# 引っ越し先のアカウントが元のアカウントを別名(alsoKnownAs)に挙げているときだけ本物の
# 引っ越しとみなす。こちらのユーザが元のアカウントをフォローしていれば引っ越し先をフォローし直して
# 元のフォローを外し、ブロック・ミュート・リストも引っ越し先に引き継ぐ
class ProcessAccountMoveJob < ApplicationJob
  queue_as :default

  def perform(old_actor_id, target_uri)
    old = Actor.find_by(id: old_actor_id)
    return if old.nil? || old.local? || target_uri.blank? || target_uri == old.ap_id

    target = fetch_target(target_uri)
    return Rails.logger.warn("🚚 Move of #{old.ap_id} ignored: #{target_uri} is unavailable") if target.nil? || target.local?
    return Rails.logger.warn("🚚 Move of #{old.ap_id} ignored: #{target.ap_id} does not list it as an alias") unless alias_of?(target, old)

    carry_over_blocks_and_mutes(old, target)
    move_follows(old, target)
    Rails.logger.info "🚚 Moved #{old.ap_id} to #{target.ap_id}"
  end

  private

  # 別名の確認には最新の内容が要るので、既知のアカウントでも取り直す
  def fetch_target(uri)
    existing = Actor.find_by(ap_id: uri)
    return ActorFetcher.new.refresh(existing) if existing

    ActorFetcher.new.fetch_and_create(uri)
  end

  def alias_of?(target, old)
    data = JSON.parse(target.raw_data.to_s)
    Array.wrap(data['alsoKnownAs']).map { |entry| ActivityPubOrigin.value_or_id(entry) }.include?(old.ap_id)
  rescue JSON::ParserError
    false
  end

  def move_follows(old, target)
    Follow.where(target_actor: old).includes(:actor).find_each do |follow|
      local = follow.actor
      next unless local&.local?

      already = local.blocking?(target) || Follow.exists?(actor: local, target_actor: target)
      unless already
        Follow.create!(actor: local, target_actor: target, show_reblogs: follow.show_reblogs,
                       notify: follow.notify, languages: follow.languages)
      end
      carry_over_list_memberships(local, old, target)
      follow.keep_home_feed = true
      follow.unfollow!
    end
  end

  def carry_over_blocks_and_mutes(old, target)
    Block.where(target_actor: old).includes(:actor).find_each do |block|
      block.actor.blocks.find_or_create_by!(target_actor: target) if block.actor&.local?
    end
    Mute.active.where(target_actor: old).includes(:actor).find_each do |mute|
      next unless mute.actor&.local?

      mute.actor.mutes.create_with(notifications: mute.notifications, expires_at: mute.expires_at)
          .find_or_create_by!(target_actor: target)
    end
  end

  # 元のフォローを外すと元のアカウントはリストからも外れるので、その前に引っ越し先を同じリストに入れる
  # (Mastodonの FollowMigrationService#migrate_list_accounts! と同じ)。引っ越し先をフォローできなかった
  # (ブロックしている)ときは入れない
  def carry_over_list_memberships(local, old, target)
    return unless Follow.exists?(actor: local, target_actor: target)

    ListMembership.where(actor: old, list_id: local.lists.select(:id)).find_each do |membership|
      ListMembership.find_or_create_by!(list_id: membership.list_id, actor: target)
    end
  end
end
