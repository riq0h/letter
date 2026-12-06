# frozen_string_literal: true

# 他サーバからの引用リクエスト(FEP-044fのQuoteRequest。Mastodon 4.5以降が送る)に応答する。
# 応答しないと、相手サーバでは引用が「承認待ち」のまま表示されない。
# 投稿の引用の許可設定(QuotePolicy)が相手を認めていれば承認(Accept)し、承認の証明
# (QuoteAuthorization)のURLを返す。認めていなければ拒否(Reject)する。
# 引用した投稿を取得できない・その投稿が実際には引用していない場合は、判断できないので応答しない
class ProcessQuoteRequestJob < ApplicationJob
  queue_as :default

  CONTEXT = [
    'https://www.w3.org/ns/activitystreams',
    { 'QuoteRequest' => 'https://w3id.org/fep/044f#QuoteRequest' }
  ].freeze

  # 受け取ったQuoteRequestから、応答に要る値(id・object・instrument)だけを渡す。埋め込まれた引用の投稿は
  # JSONの文字列にする。受け取った文書をそのまま引数にすると、Active Jobが使うキー(_aj_globalid など)を
  # 含む文書で登録に失敗する
  def self.perform_later_for(activity, requester)
    instrument = activity['instrument']
    request = {
      'id' => ActivityPubOrigin.value_or_id(activity['id']),
      'object' => ActivityPubOrigin.value_or_id(activity['object']),
      'instrument' => instrument.is_a?(Hash) ? instrument.to_json : ActivityPubOrigin.value_or_id(instrument)
    }
    perform_later(request, requester.id)
  end

  def perform(request, requester_id)
    @request = with_embedded_instrument(request)
    @requester = Actor.find_by(id: requester_id)
    return if @requester.nil? || @requester.local?

    @quoted = ActivityPubObject.find_by(ap_id: ActivityPubOrigin.value_or_id(request['object']))
    return unless @quoted&.local?

    return respond(reject_payload) unless approvable?

    quote_post = find_or_create_quote_post
    return Rails.logger.warn("💬 Quote request #{request['id']}: quoting post unavailable, not answering") unless quote_post

    respond(accept_payload(quote_post))
  end

  private

  # perform_later_for がJSONの文字列にした、埋め込まれた引用の投稿を戻す
  def with_embedded_instrument(request)
    instrument = request['instrument']
    return request unless instrument.is_a?(String) && instrument.start_with?('{')

    parsed = JSON.parse(instrument)
    parsed.is_a?(Hash) ? request.merge('instrument' => parsed) : request
  rescue JSON::ParserError
    request
  end

  def approvable?
    QuotePolicy.new(@quoted).for(@requester) == 'automatic'
  end

  def quoting_uri
    @quoting_uri ||= ActivityPubOrigin.value_or_id(@request['instrument'])
  end

  def find_or_create_quote_post
    return unless quoting_uri && ActivityPubOrigin.same_host?(quoting_uri, @requester.ap_id)

    quoting = ActivityPubObject.find_by(ap_id: quoting_uri) || import_quoting_post
    return unless quoting && quoting.actor_id == @requester.id && quotes_target?(quoting)

    quote_post = QuotePost.record!(quoting, @quoted)
    align_authorization(quote_post, quoting)
    quote_post
  end

  # 引用した投稿を取り込む。取得できなければ、リクエストに埋め込まれた投稿(本人の署名付きで届いたもの)を使う
  def import_quoting_post
    json = ActivityPubHttpClient.fetch_verified(quoting_uri, signing_actor: @quoted.actor)
    json = @request['instrument'] if json.nil? && @request['instrument'].is_a?(Hash) && @request['instrument']['id'] == quoting_uri
    return unless json.is_a?(Hash) && ActivityPubOrigin.value_or_id(json['attributedTo']) == @requester.ap_id

    activity = { 'type' => 'Create', 'actor' => @requester.ap_id, 'object' => json, 'to' => json['to'], 'cc' => json['cc'] }
    CreateActivityOrganizer.call(activity, @requester, fetched: true)
    ActivityPubObject.find_by(ap_id: quoting_uri)
  end

  def quotes_target?(quoting)
    data = quoting.raw_data.is_a?(String) ? JSON.parse(quoting.raw_data) : quoting.raw_data
    return false unless data.is_a?(Hash)

    QuotePost::QUOTE_KEYS.any? { |key| ActivityPubOrigin.value_or_id(data[key]) == @quoted.ap_id }
  rescue JSON::ParserError
    false
  end

  # 承認の証明は、引用した投稿そのものを対象にしていなければならない
  def align_authorization(quote_post, quoting)
    authorization = quote_post.quote_authorization
    authorization.update!(interacting_object_id: quoting.ap_id) if authorization.interacting_object_id != quoting.ap_id
  end

  def quote_request_object
    {
      'id' => @request['id'],
      'type' => 'QuoteRequest',
      'actor' => @requester.ap_id,
      'object' => @quoted.ap_id,
      'instrument' => quoting_uri
    }.compact
  end

  def accept_payload(quote_post)
    {
      '@context' => CONTEXT,
      'id' => "#{@quoted.actor.ap_id}#accepts/quote_requests/#{quote_post.id}",
      'type' => 'Accept',
      'actor' => @quoted.actor.ap_id,
      'to' => @requester.ap_id,
      'object' => quote_request_object,
      'result' => quote_post.quote_authorization.ap_id
    }
  end

  def reject_payload
    {
      '@context' => CONTEXT,
      'id' => "#{@quoted.actor.ap_id}#rejects/quote_requests/#{SecureRandom.hex(8)}",
      'type' => 'Reject',
      'actor' => @quoted.actor.ap_id,
      'to' => @requester.ap_id,
      'object' => quote_request_object
    }
  end

  # 配送を止めているサーバの扱い・成否の記録・送り直しは、ほかの配送と同じ(InboxDelivery)
  def respond(payload)
    result = InboxDelivery.new(payload, @quoted.actor).deliver(@requester.inbox_url)
    return unless result

    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "💬 Quote request #{@request['id']}: #{payload['type']} #{result[:success] ? 'sent' : 'not delivered'}"
  end
end
