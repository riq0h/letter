# frozen_string_literal: true

# 他サーバのアカウントの引っ越し先を確かめる。引っ越し先のアカウントが、元のアカウントを別名(alsoKnownAs)に
# 挙げているときだけ本物の引っ越しとみなす(MastodonのActivityPub::Activity::Moveと同じ)。
# 引っ越し先がこのサーバのアカウントなら、そのアカウントの別名(設定画面で並べたもの)を見る
class AccountMoveVerifier
  def initialize(old)
    @old = old
  end

  # 引っ越し先のアカウント。別名の確認には最新の内容が要るので、既知の他サーバのアカウントでも取り直す。
  # 取れなければ nil
  def fetch_target(uri)
    existing = Actor.find_by(ap_id: uri)
    return existing if existing&.local?
    return ActorFetcher.new.refresh(existing) if existing

    ActorFetcher.new.fetch_and_create(uri)
  end

  # 停止中のアカウントへの引っ越しは受け付けない(MastodonのActivityPub::Activity::Moveと同じ)
  def alias_of?(target)
    return false if target.suspended?
    return target.also_known_as.include?(@old.ap_id) if target.local?

    data = JSON.parse(target.raw_data.to_s)
    data.is_a?(Hash) && Array.wrap(data['alsoKnownAs']).map { |entry| ActivityPubOrigin.value_or_id(entry) }.include?(@old.ap_id)
  rescue JSON::ParserError
    false
  end

  # 確かめた引っ越し先を記録する(API の Account の moved に出す)
  def record!(target)
    return if @old.moved_to_actor_id == target.id

    @old.update_column(:moved_to_actor_id, target.id)
    Rails.logger.info "🚚 #{@old.ap_id} has moved to #{target.ap_id}"
  end
end
