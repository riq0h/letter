# frozen_string_literal: true

# 他サーバの人のコレクション(Mastodon 4.6のCollections、FEP-7aa9)に、このサーバのアカウント(actor)が
# 載ることへの同意。コレクションの持ち主(collection_owner)の依頼(FeatureRequest)を承認したときに作り、
# 同意の証明(FeatureAuthorization)の文書を ap_id のURLで出す。載せた側と、そのコレクションを読むほかの
# サーバは、この文書を取得して同意を確かめる。記録を消すと文書も無くなり、同意は無かったことになる
class FeatureAuthorization < ApplicationRecord
  CONTEXT = [
    'https://www.w3.org/ns/activitystreams',
    {
      'gts' => 'https://gotosocial.org/ns#',
      'FeatureAuthorization' => 'https://w3id.org/fep/7aa9#FeatureAuthorization',
      'interactingObject' => { '@id' => 'gts:interactingObject', '@type' => '@id' },
      'interactionTarget' => { '@id' => 'gts:interactionTarget', '@type' => '@id' }
    }
  ].freeze

  belongs_to :actor
  belongs_to :collection_owner, class_name: 'Actor'
  # 同意したときに保存したコレクション(APIで返す)
  belongs_to :collection, optional: true

  validates :ap_id, presence: true, uniqueness: true
  validates :collection_uri, presence: true, uniqueness: { scope: :actor_id }

  scope :given_to, ->(collection_owner) { where(collection_owner: collection_owner) }
  # コレクションそのもの、またはその中のこのアカウントの項目(FeaturedItem)を指す記録
  scope :concerning, ->(uri) { where(collection_uri: uri).or(where(item_uri: uri)) }

  after_destroy :forget_collection

  # actorがコレクションに載ることへの同意を記録する。同じコレクションへの同意が既にあれば、それを使う
  # (持ち主が外したことがこちらに届かないまま、載せ直すことがある)
  def self.grant!(actor:, collection_owner:, collection_uri:, request_uri:, collection: nil)
    authorization = find_or_initialize_by(actor: actor, collection_uri: collection_uri)
    authorization.ap_id ||= "#{Rails.application.config.activitypub.base_url}/feature_auth/#{SecureRandom.hex(16)}"
    authorization.collection = collection if collection
    authorization.update!(collection_owner: collection_owner, request_uri: request_uri)
    authorization
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    find_by(actor: actor, collection_owner: collection_owner, collection_uri: collection_uri) || raise
  end

  # 同意の証明の文書(MastodonのActivityPub::FeatureAuthorizationSerializerと同じ項目)
  def to_activitypub
    { '@context' => CONTEXT }.merge(document)
  end

  # 同意を取り消す。記録を消し(証明の文書も無くなる)、コレクションの持ち主のサーバに
  # 証明の削除を伝える(MastodonのRevokeCollectionItemServiceと同じ)
  def revoke!
    destroy!
    RevokeFeatureAuthorizationJob.perform_later(actor_id, collection_owner_id, document)
    Rails.logger.info "📚 Feature authorization revoked: #{actor.ap_id} is no longer featured in #{collection_uri}"
  end

  # コレクションを保存していない同意について、コレクションを取得して保存する。保存できた数を返す
  # (dry_run なら、保存していない同意の数を返す)
  def self.backfill_collections(dry_run: false)
    scope = where(collection_id: nil).includes(:actor, :collection_owner)
    return scope.count if dry_run

    scope.find_each.count(&:fetch_collection)
  end

  # コレクションを取得して保存する。持ち主のものと確かめられなければ保存しない
  def fetch_collection
    json = ActivityPubHttpClient.fetch_verified!(collection_uri, signing_actor: actor)
    return false unless Collection.document_of?(json, uri: collection_uri, owner: collection_owner)

    update!(collection: Collection.record!(collection_owner, json))
  rescue ActivityPubHttpClient::TemporaryFailure => e
    Rails.logger.warn "📚 Could not fetch collection #{collection_uri}: #{e.message}"
    false
  end

  # 載ったことをアカウントに通知する(Mastodonの added_to_collection)。同じ同意への通知は1つだけ
  def notify_added
    Notification.create_added_to_collection_notification(self) if collection
  end

  private

  # 同意が無くなったら、載ったことの通知を消し、ほかに同意の無いコレクションの記録も消す。
  # コレクションを消すときに一緒に消える同意は、コレクションの側で片付ける
  def forget_collection
    Notification.remove_for_activity!('FeatureAuthorization', id)
    return if collection_id.nil? || destroyed_by_association&.active_record == Collection

    Collection.where(id: collection_id).where.missing(:feature_authorizations).find_each(&:destroy!)
  end

  def document
    {
      'id' => ap_id,
      'type' => 'FeatureAuthorization',
      'interactingObject' => collection_uri,
      'interactionTarget' => actor.ap_id
    }
  end
end
