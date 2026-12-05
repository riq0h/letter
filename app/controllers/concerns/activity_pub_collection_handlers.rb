# frozen_string_literal: true

module ActivityPubCollectionHandlers
  extend ActiveSupport::Concern

  private

  # Add Activity処理（ピン留め）
  # 送り主本人の投稿だけをピン留めにする(Mastodonと同じ)。他人の投稿の作者のアクターは作らない
  def handle_add_activity
    return head(:accepted) unless featured_collection_target?

    object_ap_id = extract_activity_object_id(@activity['object'])
    return head(:accepted) unless object_ap_id

    object = FeaturedCollectionFetcher.new.resolve_pinned_status(@sender, object_ap_id)
    return head(:accepted) unless object

    create_pinned_status(@sender, object)
    head :accepted
  end

  # Remove Activity処理（ピン留め解除）
  def handle_remove_activity
    return head(:accepted) unless featured_collection_target?

    object_ap_id = extract_activity_object_id(@activity['object'])
    return head(:accepted) unless object_ap_id

    # ピン留めにできるのは送り主本人の投稿だけなので、本人の投稿だけを探す
    object = ActivityPubObject.find_by(ap_id: object_ap_id, actor: @sender)
    return head(:accepted) unless object

    destroy_pinned_status(@sender, object)
    head :accepted
  end

  # 送り主自身の featured コレクションへの追加・削除か(Mastodonと同じく、URLの一致で見る)
  def featured_collection_target?
    target = ActivityPubOrigin.value_or_id(@activity['target'])
    target.present? && target == @sender.featured_url
  end

  def create_pinned_status(actor, object)
    return if PinnedStatus.exists?(actor: actor, object: object)

    PinnedStatus.create!(
      actor: actor,
      object: object,
      position: PinnedStatus.next_position_for(actor)
    )

    Rails.logger.info "📌 Pinned status added: #{actor.username}@#{actor.domain} pinned #{object.ap_id}"
  rescue StandardError => e
    Rails.logger.error "Failed to create pinned status: #{e.message}"
  end

  def destroy_pinned_status(actor, object)
    pinned = PinnedStatus.find_by(actor: actor, object: object)
    return unless pinned

    pinned.destroy
    Rails.logger.info "📌 Pinned status removed: #{actor.username}@#{actor.domain} unpinned #{object.ap_id}"
  rescue StandardError => e
    Rails.logger.error "Failed to destroy pinned status: #{e.message}"
  end
end
