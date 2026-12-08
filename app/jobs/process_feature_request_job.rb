# frozen_string_literal: true

# 他サーバの人が、このサーバのアカウントを自分のコレクションに載せたいという依頼
# (FEP-7aa9のFeatureRequest。Mastodon 4.6以降が送る)に応答する。応答しないと、相手のサーバでは
# その項目が「承認待ち」のまま、公開のコレクションに出ない。
# コレクションが依頼した人のものだと確かめられないときは、応答しない。確かめられたら、載ってよい相手
# (FeaturePolicy)なら承認(Accept)して同意の証明(FeatureAuthorization)のURLを返し、そうでなければ
# 拒否(Reject)する(MastodonのActivityPub::Activity::FeatureRequestと同じ順)。
# 承認したときは、コレクションをAPIで返せるよう保存し(Collection)、載ったことをアカウントに通知する
# (added_to_collection)
class ProcessFeatureRequestJob < ApplicationJob
  queue_as :default

  # コレクションを取りに行けなかった(相手のサーバの一時的な不調)ときは、間を広げながら取り直す
  retry_on ActivityPubHttpClient::TemporaryFailure, wait: RemoteFetchBackoff::PROCESSING_WAIT,
                                                    attempts: RemoteFetchBackoff::PROCESSING_RETRIES + 1 do |job, error|
    Rails.logger.warn "📚 Gave up answering feature request #{job.arguments.first['id']}: #{error.message}"
  end

  # 受け取ったFeatureRequestから、応答に要る値(id・object・instrument)だけを渡す。受け取った文書を
  # そのまま引数にすると、Active Jobが使うキー(_aj_globalid など)を含む文書で登録に失敗する
  def self.perform_later_for(activity, requester)
    request = %w[id object instrument].index_with { |key| ActivityPubOrigin.value_or_id(activity[key]) }
    perform_later(request, requester.id)
  end

  def perform(request, requester_id)
    @request = request
    @requester = Actor.find_by(id: requester_id)
    return if @requester.nil? || @requester.local?
    # 依頼のidは、送り主と同じサーバのものでなければならない
    return unless ActivityPubOrigin.same_host?(@requester.ap_id, request['id'])

    @featured = Actor.find_by(ap_id: request['object'], local: true)
    return if @featured.nil?

    return Rails.logger.warn("📚 Feature request #{request['id']}: collection unverifiable, not answering") unless collection_of_requester?
    return reject unless FeaturePolicy.new(@featured).allows?(@requester)

    authorization = grant_authorization
    authorization.notify_added
    answer(accept_payload(authorization))
  end

  private

  def collection_uri
    @request['instrument']
  end

  # コレクションが、依頼した人のものか。同意して保存してあるコレクションは確かめてあるので、取りに行かない。
  # それ以外は、コレクションの文書を取得して持ち主を確かめる(承認したら、この文書を保存する)
  def collection_of_requester?
    return false unless ActivityPubOrigin.same_host?(collection_uri, @requester.ap_id)

    @collection = Collection.find_by(account: @requester, uri: collection_uri)
    return true if @collection

    json = ActivityPubHttpClient.fetch_verified!(collection_uri, signing_actor: @featured)
    @collection_json = json if Collection.document_of?(json, uri: collection_uri, owner: @requester)
    @collection_json.present?
  end

  # 同意を記録できなければ、コレクションも保存しない(同意の無いコレクションを残さない)
  def grant_authorization
    Collection.transaction do
      FeatureAuthorization.grant!(actor: @featured, collection_owner: @requester, collection_uri: collection_uri,
                                  request_uri: @request['id'],
                                  collection: @collection || Collection.record!(@requester, @collection_json))
    end
  end

  # 拒否する。同じコレクションに前に同意していれば(そのあとで規則が変わった)、その記録も消す。
  # Mastodonでは1つのコレクションに同じ人の項目は1つだけで、新しい依頼が来た時点で前の項目は外されて
  # いるので、証明の削除は送らない
  def reject
    FeatureAuthorization.given_to(@requester).where(actor: @featured, collection_uri: collection_uri).destroy_all
    answer(reject_payload)
  end

  # idは依頼ごとに変える(Mastodonも項目ごとに別のidを使う)。同じ依頼への答えは同じidになる
  def accept_payload(authorization)
    request_digest = Digest::SHA256.hexdigest(@request['id'].to_s)[0, 16]
    {
      '@context' => 'https://www.w3.org/ns/activitystreams',
      'id' => "#{@featured.ap_id}#accepts/feature_requests/#{authorization.id}-#{request_digest}",
      'type' => 'Accept',
      'actor' => @featured.ap_id,
      'to' => @requester.ap_id,
      'object' => @request['id'],
      'result' => authorization.ap_id
    }
  end

  def reject_payload
    {
      '@context' => 'https://www.w3.org/ns/activitystreams',
      'id' => "#{@featured.ap_id}#rejects/feature_requests/#{SecureRandom.hex(8)}",
      'type' => 'Reject',
      'actor' => @featured.ap_id,
      'to' => @requester.ap_id,
      'object' => @request['id']
    }
  end

  # 配送を止めているサーバの扱い・成否の記録・送り直しは、ほかの配送と同じ(InboxDelivery)
  def answer(payload)
    Rails.logger.info "📚 Feature request #{@request['id']} from #{@requester.ap_id} for #{collection_uri}: #{payload['type']}"
    result = InboxDelivery.new(payload, @featured).deliver(@requester.inbox_url)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "📚 Feature request #{@request['id']}: #{payload['type']} #{result[:success] ? 'sent' : 'not delivered'}"
  end
end
