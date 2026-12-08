# frozen_string_literal: true

# 他サーバのアカウントの文書の movedTo(引っ越し先)を確かめて記録する。引っ越し先のアカウントが元のアカウントを
# 別名(alsoKnownAs)に挙げていれば記録し、挙げていない(か停止中な)ら記録を消す。Mastodonは movedTo をそのまま記録するが、
# 確かめずに載せると、他人のアカウントを引っ越し先と偽れるので、Move を受けたときと同じ確認をする。
# フォローの付け替えはしない(Move を受けたときだけ。Mastodonと同じ)
class CheckAccountMovedToJob < ApplicationJob
  queue_as :pull

  def perform(old_actor_id, target_uri)
    old = Actor.find_by(id: old_actor_id, local: false)
    return if old.nil? || target_uri.blank? || target_uri == old.ap_id
    # 確かめる前に文書が変わっていれば、新しい文書を受け取ったときに積んだジョブに任せる
    return unless RemoteActorRecorder.moved_to_uri(old) == target_uri

    verifier = AccountMoveVerifier.new(old)
    target = verifier.fetch_target(target_uri)
    # 引っ越し先を取れなかったときは、今の記録のままにする(次に文書を受け取ったときに確かめ直す)
    return if target.nil?

    if verifier.alias_of?(target)
      verifier.record!(target)
    elsif old.moved_to_actor_id
      old.update_column(:moved_to_actor_id, nil)
      Rails.logger.info "🚚 #{old.ap_id} names #{target_uri} as its new account, which is suspended or does not list it as an alias"
    end
  end
end
