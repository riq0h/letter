# frozen_string_literal: true

# コレクションに載ることへの同意を取り消したこと(同意の証明の削除)を、コレクションの持ち主のサーバに伝える。
# 受け取ったサーバは、その項目をコレクションから外す(MastodonのRevokeCollectionItemServiceが送るものと同じ形)。
# 記録は先に消してあるので、証明の文書(id・interactingObject・interactionTarget)を引数で受け取る。
# 配送を止めているサーバの扱い・成否の記録・送り直しは、ほかの配送と同じ(InboxDelivery)
class RevokeFeatureAuthorizationJob < ApplicationJob
  queue_as :default

  def perform(actor_id, collection_owner_id, authorization)
    actor = Actor.find_by(id: actor_id, local: true)
    collection_owner = Actor.find_by(id: collection_owner_id)
    return if actor.nil? || collection_owner.nil? || collection_owner.inbox_url.blank?

    result = InboxDelivery.new(delete_payload(actor, authorization), actor).deliver(collection_owner.inbox_url)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "📚 Delete of feature authorization #{authorization['id']} " \
                      "#{result[:success] ? 'sent' : 'not delivered'} to #{collection_owner.ap_id}"
  end

  private

  def delete_payload(actor, authorization)
    {
      '@context' => FeatureAuthorization::CONTEXT,
      'id' => "#{authorization['id']}#delete",
      'type' => 'Delete',
      'actor' => actor.ap_id,
      'to' => [Rails.application.config.activitypub.public_collection_url],
      'object' => authorization
    }
  end
end
