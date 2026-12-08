# frozen_string_literal: true

module ActivityPubCollectionHandlers
  extend ActiveSupport::Concern

  private

  # Add Activity処理（ピン留め・注目のハッシュタグ）
  # 送り主本人の投稿だけをピン留めにする(Mastodonと同じ)。他人の投稿の作者のアクターは作らない。
  # 手元に無い投稿は、受信の処理の中では取りに行かず(その間、受信のスレッドが塞がるため)、ジョブで取り込む
  def handle_add_activity
    return handle_featured_item_added if featured_item_added?
    return head(:accepted) unless featured_collection_target?
    return handle_featured_tag(:add) if hashtag_object?

    object_ap_id = extract_activity_object_id(@activity['object'])
    return head(:accepted) unless object_ap_id

    if ActivityPubObject.exists?(ap_id: object_ap_id)
      FeaturedCollectionFetcher.new.add_pin(@sender, object_ap_id)
    elsif ActivityPubOrigin.same_host?(object_ap_id, @sender.ap_id)
      FetchPinnedStatusJob.perform_later(@sender.id, object_ap_id)
    end
    head :accepted
  end

  # Remove Activity処理（ピン留め・注目のハッシュタグの解除）
  def handle_remove_activity
    object_ap_id = extract_activity_object_id(@activity['object'])
    return handle_feature_withdrawn(object_ap_id) if feature_withdrawn?(object_ap_id)
    return head(:accepted) unless featured_collection_target?
    return handle_featured_tag(:remove) if hashtag_object?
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

  # 注目のハッシュタグの追加・削除。Mastodonは featured コレクションへの Add・Remove で、Hashtag を送る
  def hashtag_object?
    @activity['object'].is_a?(Hash) && @activity['object']['type'] == 'Hashtag'
  end

  def handle_featured_tag(operation)
    FeaturedTagsCollectionFetcher.new.public_send(operation, @sender, @activity['object'])
    head :accepted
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
