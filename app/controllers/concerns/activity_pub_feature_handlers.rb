# frozen_string_literal: true

# 他サーバの人のコレクション(Mastodon 4.6のCollections、FEP-7aa9)に、このサーバのアカウントが載ることに
# ついての活動。載せたいという依頼に答え、載せた・外した・コレクションを消したという知らせで、
# 同意の記録(FeatureAuthorization)を合わせる。同意したコレクション(Collection)は、持ち主の更新(Update)で合わせる
module ActivityPubFeatureHandlers
  extend ActiveSupport::Concern

  private

  # 載せたいという依頼(FeatureRequest)。コレクションの取得と応答の配送があるため、ジョブで処理する
  def handle_feature_request_activity
    ProcessFeatureRequestJob.perform_later_for(@activity, @sender)
    Rails.logger.info "📚 Feature request from #{@sender.ap_id} for #{ActivityPubOrigin.value_or_id(@activity['object'])}"

    head :accepted
  end

  # 送り主のコレクションのうち、こちらが同意したものへの追加(Add)か
  def featured_item_added?
    feature_authorizations_for_target.exists?
  end

  # 同意したコレクションに載せたという知らせ。項目(FeaturedItem)のURIを覚えておき、外したという知らせ
  # (Remove。objectはこのURI)と突き合わせる。項目のURIは、コレクションと同じサーバのものだけを受け付ける
  def handle_featured_item_added
    item = @activity['object']
    if item.is_a?(Hash) && ActivityPubOrigin.same_host?(item['id'], @sender.ap_id)
      featured = ActivityPubOrigin.value_or_id(item['featuredObject'])
      authorization = feature_authorizations_for_target.find { |candidate| candidate.actor.ap_id == featured }
      authorization&.update!(item_uri: item['id'])
    end

    head :accepted
  end

  # 送り主が、こちらが同意したコレクションかその中のこちらの項目を、外した・消したという知らせか
  def feature_withdrawn?(object_id)
    object_id.is_a?(String) && FeatureAuthorization.given_to(@sender).concerning(object_id).exists?
  end

  # 持ち主の側ではもう載っていないので、同意の記録を消すだけで、証明の削除は送らない
  def handle_feature_withdrawn(object_id)
    FeatureAuthorization.given_to(@sender).concerning(object_id).find_each do |authorization|
      authorization.destroy!
      Rails.logger.info "📚 No longer featured in #{authorization.collection_uri} (removed by #{@sender.ap_id})"
    end

    head :accepted
  end

  def featured_collection?(object_data)
    Array.wrap(object_data['type']).include?('FeaturedCollection')
  end

  # 持ち主がコレクションを編集したという知らせ(Update)。同意して保存してあるコレクションだけを合わせる
  # (MastodonのActivityPub::Activity::Updateと同じく、送り主が持ち主であるものだけ)
  def update_featured_collection(object_data)
    collection = Collection.find_by(account: @sender, uri: object_data['id'])
    return if collection.nil? || ActivityPubOrigin.value_or_id(object_data['attributedTo']) != @sender.ap_id

    collection.update_from_activitypub!(object_data)
    Rails.logger.info "📚 Collection updated: #{collection.uri}"
  end

  def feature_authorizations_for_target
    target = ActivityPubOrigin.value_or_id(@activity['target'])
    FeatureAuthorization.given_to(@sender).where(collection_uri: target.presence)
  end
end
