# frozen_string_literal: true

# 転送(署名者≠actor)・リレー経由、または本文を含まずURLだけで届いたCreateの投稿を、
# 元のサーバから取り直して取り込むジョブ。リレーが投稿のURLだけを中継してきた(Announce)ときは
# 作者が名乗られていないので、取り直した投稿の作者が投稿と同じサーバの人であることを確かめる。
# 転送されてきた本文は転送者しか署名しておらず、作者本人のものと確認できないため使わない。
# 投稿のidから直接取得し(idと取得元の一致を検証)、作者が名乗られた本人であることを確かめてから、
# 作者本人から直接届いた場合と同じ処理(CreateActivityOrganizer)に渡す。
# フォロワー限定などの投稿も取れるよう、ローカルのアカウントで署名して取得する(Mastodonも署名付きで取得する)
class FetchForwardedObjectJob < ApplicationJob
  queue_as :default
  # 2つのリレーが同じ投稿をほぼ同時に中継してくる。同じ投稿の取得は1つずつ行い、後のジョブは、先のジョブが
  # 取り込んだ投稿を見て取りに行かずに終わる。順番を待つジョブはワーカーを使わない(solid_queue の blocked)
  limits_concurrency to: 1, key: ->(object_uri, *) { object_uri }, duration: 15.minutes
  # データベースのロックなどで取り込めなかったときは、時間を置いてやり直す
  retry_on CreateActivityOrganizer::RetryableFailure, wait: :polynomially_longer, attempts: 5
  # 元のサーバが一時的に応答しなかったときは、間を広げながら取り直す
  retry_on ActivityPubHttpClient::TemporaryFailure, wait: RemoteFetchBackoff::PROCESSING_WAIT,
                                                    attempts: RemoteFetchBackoff::PROCESSING_RETRIES + 1 do |job, error|
    Rails.logger.warn "🔀 Gave up fetching forwarded object #{job.arguments.first}: #{error.message}"
  end

  # delivered_to_id: 個人のinboxに届いたときの、そのinboxの持ち主のid
  def perform(object_uri, claimed_actor_uri, relay_id = nil, delivered_to_id = nil)
    return if ActivityPubObject.exists?(ap_id: object_uri)
    return if claimed_actor_uri && !ActivityPubOrigin.same_host?(object_uri, claimed_actor_uri)

    relay = relay_id && Relay.find_by(id: relay_id)
    # URLだけで中継された投稿は、中継されたことだけが受け取る理由になる。待っている間にそのリレーを
    # 「送るだけ」にしていたら、取りに行かない
    return if claimed_actor_uri.nil? && relay && !relay.bidirectional?

    object = ActivityPubHttpClient.fetch_verified!(object_uri, signing_actor: Actor.find_by(local: true))
    return unless object.is_a?(Hash) && object['id'] == object_uri

    author_uri = ActivityPubOrigin.value_or_id(object['attributedTo'])
    return unless ActivityPubOrigin.same_host?(object_uri, author_uri)

    if claimed_actor_uri && author_uri != claimed_actor_uri
      Rails.logger.warn "🛡️ Forwarded object #{object_uri}: author #{author_uri.inspect} differs from claimed #{claimed_actor_uri}"
      return
    end

    author = Actor.find_by(ap_id: author_uri) || ActorFetcher.new.fetch_and_create(author_uri)
    return unless author

    activity = {
      'type' => 'Create', 'actor' => author_uri, 'object' => object,
      'to' => object['to'], 'cc' => object['cc']
    }
    result = CreateActivityOrganizer.call(activity, author,
                                          preserve_relay_info: relay,
                                          delivered_to: delivered_to_id && Actor.find_by(id: delivered_to_id, local: true))
    raise CreateActivityOrganizer::RetryableFailure, result.error if result.retryable?

    Rails.logger.info "🔀 Forwarded object #{object_uri} imported from its origin" if result.success? && result.object
  end
end
