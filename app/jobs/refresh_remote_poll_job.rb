# frozen_string_literal: true

# 他サーバの投票を元のサーバから取り直して反映するジョブ(Mastodonの ActivityPub::FetchRemotePollService と同じ)。
# 取り直した投稿は、作者本人から届いたUpdateと同じ処理で反映する(票数と締切。新しい編集があれば本文なども)。
# 投票を表示したときに、取得から時間がたった投票について積む(Poll#refresh_later)
class RefreshRemotePollJob < ApplicationJob
  include ActivityPubObjectHandlers

  queue_as :pull

  # on_behalf_of_id: 投票を表示したこのサーバのアカウント。その鍵で署名して取りに行く
  # (フォロワー限定の投稿も取れるように。Mastodonも表示した人の名前で取りに行く)
  def perform(poll_id, on_behalf_of_id = nil)
    poll = Poll.find_by(id: poll_id)
    # 積んだ後に届いたUpdateなどで新しくなっていれば、取りに行かない
    return unless poll&.possibly_stale?

    refresh(poll.object, on_behalf_of_id)
    defer_if_final_tally_missing(poll_id)
  end

  private

  def refresh(object, on_behalf_of_id)
    data = ActivityPubHttpClient.fetch_verified(object.ap_id, signing_actor: signing_actor(on_behalf_of_id))
    return unless authored_document?(object, data)

    @sender = object.actor
    update_object_content(data)
  end

  def signing_actor(actor_id)
    (actor_id && Actor.find_by(id: actor_id, local: true)) || Actor.find_by(local: true)
  end

  # 取り直した文書が、その投稿の作者のものか(消された投稿の Tombstone は使わない)
  def authored_document?(object, data)
    data.is_a?(Hash) && data['id'] == object.ap_id && data['type'] != 'Tombstone' &&
      ActivityPubOrigin.value_or_id(data['attributedTo']) == object.actor.ap_id
  end

  # 締め切った投票の最終の票数を反映できなかったとき(相手のサーバが応答しない・投稿が消えた・
  # 作者の違う文書や票数の無い文書が返ったなど)は、投稿を表示するたびに取りに行かないよう、
  # Poll::RETRY_INTERVAL_AFTER_END のあいだ積まない。締め切る前の投票は、Poll::REFRESH_INTERVAL の後に
  # 投票を表示すれば、また取りに行く
  def defer_if_final_tally_missing(poll_id)
    poll = Poll.find_by(id: poll_id)
    poll.defer_refresh(Poll::RETRY_INTERVAL_AFTER_END) if poll&.expired? && poll.possibly_stale?
  end
end
