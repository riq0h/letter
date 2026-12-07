# frozen_string_literal: true

# 他サーバから取りに行くジョブが、相手のサーバの一時的な不調(応答が無い・501を除く5xx・401・408・429)で取れなかったときに
# 取り直すまでの間隔と回数。Mastodonの間隔の2倍にする。回数はMastodonと同じ。
# 「無い」などの変わらない答え(そのほかの4xx・501)では、取り直さない(ジョブは TemporaryFailure だけをやり直す)
module RemoteFetchBackoff
  # 受信した活動の処理の中で取りに行くもの(ブーストされた投稿・転送された投稿・引用の承認の証明)。
  # MastodonはActivityPub::ProcessingWorkerの中で取りに行き、Sidekiqの既定の間隔(count**4 + 15秒と
  # ゆらぎ)で8回やり直す。2倍の間隔だと、最後のやり直しまで2時間半ほど
  PROCESSING_RETRIES = 8
  # 取りに行くだけのジョブ。MastodonはExponentialBackoff(15 + 10 * count**4 秒と、10 * count**4 秒までのゆらぎ)で、
  # 引用された投稿は5回(RefetchAndVerifyQuoteWorker)、メンションされたアカウントは7回(MentionResolveWorker)、
  # メディアは3回(RedownloadMediaWorker)やり直す
  QUOTE_RETRIES = 5
  MENTION_RETRIES = 7
  MEDIA_RETRIES = 3

  # retry_on の wait に渡す。executions は、これまでに実行した回数(最初の失敗の後は1)
  PROCESSING_WAIT = ->(executions) { RemoteFetchBackoff.processing_wait(executions - 1) }
  PULL_WAIT = ->(executions) { RemoteFetchBackoff.pull_wait(executions - 1) }

  def self.processing_wait(count)
    ((((count**4) + 15) * 2) + rand(0..(20 * (count + 1)))).seconds
  end

  def self.pull_wait(count)
    (((15 + (10 * (count**4))) * 2) + rand(0..(20 * (count**4)))).seconds
  end
end
