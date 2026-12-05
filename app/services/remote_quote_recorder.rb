# frozen_string_literal: true

# 他サーバの投稿の引用を記録する。受信(Create)と取得(検索・返信の取り込み・ブーストの対象)で同じものを使う。
# 引用元は quote(FEP-044f)・_misskey_quote・quoteUrl・quoteUri のどれかから読む(QuotePost.quoted_uri)。
# - 引用元の投稿を知っていれば、その場で記録する
# - 知らなければ、投稿を取り込む処理の中では相手のサーバへ取りに行かず、ジョブ(FetchQuotedObjectJob)で
#   取りに行ってから記録する(Mastodonは取り込みの中で取りに行く。ActivityPub::VerifyQuoteService)。
#   こちらのユーザがドメインブロックしているサーバの投稿は取りに行かない
class RemoteQuoteRecorder
  def initialize(object)
    @object = object
  end

  # fetch: false のときは、知らない引用元を取りに行かない(引用元として取り込んだ投稿が、さらに別の投稿を
  # 引用しているとき。引用をたどる取り込みが続かないようにする)。
  # notify: false のときは、こちらの投稿の引用を記録しても通知を作らない(古い投稿を取得したとき)。
  # 保存の失敗は呼び出す側(RemoteStatusImporter)に投げる。ロックの競合なら投稿ごとやり直し、それ以外なら引用だけを付けない
  def record(object_data, fetch: true, notify: true)
    quoted_uri = QuotePost.quoted_uri(object_data)
    return if quoted_uri.blank?

    quoted_object = ActivityPubObject.find_by(ap_id: quoted_uri)
    return record_quote(quoted_object, notify: notify) if quoted_object

    FetchQuotedObjectJob.perform_later(@object.id, quoted_uri) if fetch && fetchable?(quoted_uri)
    nil
  end

  def record_quote(quoted_object, notify: true)
    return if quoted_object.id == @object.id
    # こちらの投稿の引用の許可設定が認めない相手の引用は記録しない(承認の証明も通知も出さない)
    return if quoted_object.local? && QuotePolicy.new(quoted_object).for(@object.actor) == 'denied'

    quote_post = QuotePost.record!(@object, quoted_object, notify: notify)
    Rails.logger.info "💬 Quote post recorded: #{quote_post.id} quotes #{quoted_object.ap_id}"
    quote_post
  end

  private

  # http(s)の、このサーバ以外のURIで、ドメインブロックしていないサーバのもの
  # (このサーバの投稿は、すべて知っている。見つからないのは消した投稿)
  def fetchable?(uri)
    host = ActivityPubOrigin.host_of(uri)
    return false if host.blank? || ActivityPubOrigin.same_host?(uri, Rails.application.config.activitypub.base_url)

    !DomainBlock.exists?(domain: host)
  end
end
