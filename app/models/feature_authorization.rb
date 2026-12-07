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

  validates :ap_id, presence: true, uniqueness: true
  validates :collection_uri, presence: true, uniqueness: { scope: :actor_id }

  scope :given_to, ->(collection_owner) { where(collection_owner: collection_owner) }
  # コレクションそのもの、またはその中のこのアカウントの項目(FeaturedItem)を指す記録
  scope :concerning, ->(uri) { where(collection_uri: uri).or(where(item_uri: uri)) }

  # actorがコレクションに載ることへの同意を記録する。同じコレクションへの同意が既にあれば、それを使う
  # (持ち主が外したことがこちらに届かないまま、載せ直すことがある)
  def self.grant!(actor:, collection_owner:, collection_uri:, request_uri:)
    authorization = find_or_initialize_by(actor: actor, collection_uri: collection_uri)
    authorization.ap_id ||= "#{Rails.application.config.activitypub.base_url}/feature_auth/#{SecureRandom.hex(16)}"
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

  private

  def document
    {
      'id' => ap_id,
      'type' => 'FeatureAuthorization',
      'interactingObject' => collection_uri,
      'interactionTarget' => actor.ap_id
    }
  end
end
