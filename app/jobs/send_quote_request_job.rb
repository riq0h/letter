# frozen_string_literal: true

# 他サーバの投稿を引用したとき、作者のサーバに承認を求める(FEP-044fのQuoteRequest。Mastodon 4.5以降)。
# 承認(Accept)が届くまで、Mastodonでは引用が承認待ちとして扱われる。
# 承認の仕組みを持たないサーバ(Misskeyなど)はこのリクエストを無視し、従来どおりの引用として表示する
class SendQuoteRequestJob < ApplicationJob
  class DeliveryFailed < StandardError; end

  # 埋め込む投稿で使う語(投稿の文書のcontext)に、QuoteRequestを足したもの
  CONTEXT = [
    'https://www.w3.org/ns/activitystreams',
    ActivityPubObjectSerializer::POST_CONTEXT.grep(Hash).reduce({}, :merge)
                                             .merge('QuoteRequest' => 'https://w3id.org/fep/044f#QuoteRequest')
  ].freeze

  queue_as :default

  # 相手サーバが応答しない・5xxなどの一時的な失敗は、間を空けて送り直す
  retry_on DeliveryFailed, wait: :polynomially_longer, attempts: 5

  def perform(quote_post_id)
    quote_post = QuotePost.find_by(id: quote_post_id)
    return if quote_post.nil? || quote_post.approved?

    requester = quote_post.actor
    author = quote_post.quoted_object&.actor
    return unless requester&.local? && author && !author.local?

    result = ActivitySender.new.send_activity(activity: payload(quote_post), target_inbox: author.inbox_url,
                                              signing_actor: requester)
    # 届かなかった理由は、ActivitySenderがwarnで残している
    Rails.logger.info "💬 Quote request #{quote_post.quote_request_ap_id} #{result[:success] ? 'sent' : 'not delivered'}"
    raise DeliveryFailed, result[:error].to_s if UnavailableServer.delivery_failure?(result)
  end

  private

  # 引用した投稿(instrument)は、文書ごと埋め込む(MastodonのQuoteRequestSerializerの allow_post_inlining と同じ)。
  # フォロワー限定の投稿は相手のサーバから取りに来られないので、埋め込まないと相手が承認できない
  def payload(quote_post)
    {
      '@context' => CONTEXT,
      'id' => quote_post.quote_request_ap_id,
      'type' => 'QuoteRequest',
      'actor' => quote_post.actor.ap_id,
      'object' => quote_post.quoted_object.ap_id,
      'instrument' => ActivityPubObjectSerializer.new(quote_post.object).to_activitypub.except('@context')
    }
  end
end
