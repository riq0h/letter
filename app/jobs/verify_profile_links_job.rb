# frozen_string_literal: true

# プロフィールの補足情報のリンクの持ち主を確かめるジョブ(MastodonのVerifyAccountLinksWorkerと同じ)。
# 他サーバのページを取りに行くので、受信や配送の処理とは別に動かす。取得の失敗は確かめられなかったものとして
# 扱い、再試行はしない(Mastodonと同じ)
class VerifyProfileLinksJob < ApplicationJob
  queue_as :pull
  # 同じアカウントのジョブが実行を待っているか動いている間は、あとから来たジョブを捨てる
  # (Mastodonの lock: :until_executed と同じ。他サーバのアカウントの遅らせたジョブは、実行の順番が来たときに比べる)
  limits_concurrency to: 1, key: ->(actor_id) { actor_id }, duration: 1.hour, on_conflict: :discard

  def perform(actor_id)
    actor = Actor.find_by(id: actor_id)
    return unless actor

    ProfileLinkVerifier.new.verify(actor)
  end
end
