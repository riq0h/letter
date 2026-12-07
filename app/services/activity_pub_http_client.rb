# frozen_string_literal: true

require 'net/http'

class ActivityPubHttpClient
  include SsrfProtection
  include ActivityPubUtilityHelpers

  # 相手のサーバの一時的な不調(応答が無い・5xxなど)で取得できなかった。ジョブはこれを上げて、時間を置いて取り直す
  class TemporaryFailure < StandardError; end

  # 時間を置けば取れる見込みのある応答(501を除く5xxのほか、署名を確かめられなかった・混んでいる・
  # 待ちきれなかったという答え)。そのほかの4xxと501は、取り直しても変わらない(Mastodonと同じ)
  TEMPORARY_FAILURE_STATUSES = [401, 408, 429].freeze

  USER_AGENT = InstanceConfig.user_agent
  ACCEPT_HEADERS = 'application/activity+json, application/ld+json; profile="https://www.w3.org/ns/activitystreams"'
  DEFAULT_TIMEOUT = 10

  def self.fetch_object(uri, timeout: DEFAULT_TIMEOUT)
    new.fetch_object(uri, timeout: timeout)
  end

  def self.fetch_verified(uri, timeout: DEFAULT_TIMEOUT, signing_actor: nil, follow_alternate: false)
    new.fetch_verified(uri, timeout: timeout, signing_actor: signing_actor, follow_alternate: follow_alternate)
  end

  # fetch_verified と同じ。ただし、相手のサーバの一時的な不調で取得できなかったときは TemporaryFailure を上げる
  # (時間を置いて取り直すジョブが使う)。それ以外で取得できなければ nil
  def self.fetch_verified!(uri, timeout: DEFAULT_TIMEOUT, signing_actor: nil)
    new.fetch_verified!(uri, timeout: timeout, signing_actor: signing_actor)
  end

  def fetch_verified!(uri, timeout: DEFAULT_TIMEOUT, signing_actor: nil)
    json = fetch_verified(uri, timeout: timeout, signing_actor: signing_actor)
    raise TemporaryFailure, "#{uri} (HTTP #{last_status || 'no response'})" if json.nil? && temporarily_unavailable?

    json
  end

  # 識別子を検証して取得する(投稿・アクターなど、名義が問題になる文書はこちらを使う)。
  # 文書のidが、実際に応答したURL(リダイレクト後)と一致する場合だけ返す。一致しなければ、
  # 文書が名乗るidをリダイレクトなしで取り直し、そのURL自身が同じidを返すことを確認する。
  # (他ホストへのリダイレクトや、他人のidを名乗る文書で名義をかたる攻撃への対策。
  #  Mastodon GHSA-288h-6j8h-6x5j と同じ考え方)
  #
  # follow_alternate: true のときは、uri がActivityPubの文書でなくWebページなどを返しても、その応答が
  # Linkヘッダーか<link rel="alternate">で示すActivityPubの文書を1段だけたどる(URLの検索で使う。
  # MastodonのFetchResourceServiceと同じ)。示された文書は、転送を追わずに取得し、そのURL自身をidとして
  # 名乗るものだけを返す。その先がまたWebページでも、それ以上はたどらない。Linkヘッダーの示す文書が
  # 取れなければ、HTMLの<link>の示す文書を試す
  def fetch_verified(uri, timeout: DEFAULT_TIMEOUT, signing_actor: nil, follow_alternate: false)
    @alternate_uris = []
    @find_alternate = follow_alternate
    json = fetch_object(uri, timeout: timeout, signing_actor: signing_actor)
    @find_alternate = false
    return fetch_first_alternate(@alternate_uris, timeout, signing_actor) if @alternate_uris.any?
    return nil unless json.is_a?(Hash) && json['id'].is_a?(String)
    return json if json['id'] == uri && @final_uri == uri

    canonical = json['id']
    json = fetch_self_identified(canonical, timeout, signing_actor)
    return json if json

    Rails.logger.warn "🛡️ Rejected ActivityPub document with unverifiable id: requested #{uri}, claims #{canonical}"
    nil
  ensure
    @follow_redirects = true
    @find_alternate = false
  end

  def fetch_object(uri, timeout: DEFAULT_TIMEOUT, signing_actor: nil)
    @last_status = @last_status_uri = nil
    @network_failure = false
    return nil unless validate_url_for_ssrf!(uri)
    # HTTP署名が明示的に指定されている場合は署名付きで送信
    return fetch_with_signature(uri, signing_actor, timeout) if signing_actor

    domain = extract_domain_from_uri(uri)

    # 学習済みの署名必須ドメインの場合は最初から署名付きで送信
    return fetch_with_learned_signature(uri, domain, timeout) if signature_required_for_domain?(domain)

    # 通常のリクエストを試行
    response = attempt_unsigned_request(uri, timeout)
    # リダイレクト上限超過・リダイレクト先のSSRF拒否時はnil
    return nil unless response

    # 応答がActivityPubの文書を別のURLで示していれば、署名して取り直さずに、そちらを取りに行く(fetch_verified)
    @alternate_uris = alternate_document_uris(@final_uri, response, signed: false)
    return nil if @alternate_uris.any?

    # 署名が必要な場合は学習して再試行
    return handle_signature_requirement(uri, domain, response, timeout) if requires_signature?(response)

    return nil unless response.success?
    return nil unless activitypub_document?(uri, response)

    JSON.parse(response.body)
  rescue StandardError => e
    @network_failure = transient_network_error?(e)
    log_fetch_failure(uri, e)
    nil
  end

  # 直前の取得で、uri自身が「その文書は無い」(404/410)と答えたか。
  # リダイレクト先や、文書が名乗った別のidが無かっただけの場合は含めない
  def gone?(uri)
    @last_status_uri == uri && [404, 410].include?(@last_status)
  end

  # 直前の取得で、最後に受け取った応答のステータス(応答が無ければnil)
  attr_reader :last_status

  # 直前の取得が、相手のサーバの一時的な不調(接続できない・応答が無い・501を除く5xx・401・408・429)で失敗したか。
  # 404・410・501などの答えや、取得先として使えないURLは含めない(取り直しても同じ結果になる)
  def temporarily_unavailable?
    return true if @network_failure
    return false if @last_status.blank?

    (@last_status >= 500 && @last_status != 501) || TEMPORARY_FAILURE_STATUSES.include?(@last_status)
  end

  private

  # 相手のサーバの事情(応答が無い・壊れたJSONなど)はwarn、こちらの不具合はerrorで残す
  def log_fetch_failure(uri, error)
    message = "Failed to fetch ActivityPub object #{uri}: #{error.class}: #{error.message}"
    case error
    when JSON::ParserError, *OutboundHttp::NETWORK_ERRORS then Rails.logger.warn "⚠️ #{message}"
    else Rails.logger.error "❌ #{message}"
    end
  end

  # 接続できない・応答が途切れたなど、時間を置けば取れる見込みのある失敗か(ファイル記述子の不足のような、
  # こちら側の事情によるOSのエラーも、時間を置けば直る見込みがあるので含む)。
  # 取得先として使えないアドレスや、大きすぎる応答は含めない(取り直しても同じ結果になる)
  def transient_network_error?(error)
    return false if error.is_a?(OutboundHttp::BlockedAddressError) || error.is_a?(OutboundHttp::BodyTooLargeError)

    OutboundHttp::NETWORK_ERRORS.any? { |klass| error.is_a?(klass) }
  end

  def record_status(uri, response)
    @last_status = response.code.to_i
    @last_status_uri = uri
  end

  # uri を転送を追わずに取得し、その文書が uri 自身をidとして名乗るときだけ返す
  def fetch_self_identified(uri, timeout, signing_actor)
    @follow_redirects = false
    @final_uri = nil
    json = fetch_object(uri, timeout: timeout, signing_actor: signing_actor)
    json if json.is_a?(Hash) && json['id'] == uri && @final_uri == uri
  end

  # 示されたURLを順に、転送を追わずに取得し、そのURL自身をidとして名乗る最初の文書を返す
  def fetch_first_alternate(uris, timeout, signing_actor)
    uris.each do |alternate|
      json = fetch_self_identified(alternate, timeout, signing_actor)
      return json if json
    end
    nil
  end

  # ActivityPubの文書でない応答が、ActivityPubの文書として示すURLを試す順に返す(探さない取得のとき・
  # 示していないときは空)。応答したURL自身は除く。署名なしの応答が自分自身を示しているときは空にして、
  # 同じURLを署名して取り直す判断に任せる
  def alternate_document_uris(uri, response, signed:)
    return [] unless @find_alternate && response.code.to_i == 200
    return [] if ActivityPubContentType.acceptable?(response.headers['content-type'])

    html = response.body if html_response_to_activitypub_request?(response)
    alternates = ActivityPubAlternateLink.find_all(link_header: response.headers['link'], html: html, base_url: uri)
    return [] if !signed && alternates.include?(uri)

    alternates -= [uri]
    Rails.logger.info "🔗 #{uri} points to ActivityPub documents at #{alternates.join(', ')}" if alternates.any?
    alternates
  end

  # 学習済み署名でリクエスト
  def fetch_with_learned_signature(uri, domain, timeout)
    Rails.logger.info "🔐 Using learned HTTP signature for domain #{domain}"
    signing_actor = Actor.find_by(local: true)
    fetch_with_signature(uri, signing_actor, timeout) if signing_actor
  end

  # 署名なしリクエスト試行
  def attempt_unsigned_request(uri, timeout, redirect_depth: 0)
    return nil if redirect_depth > SAFE_GET_MAX_REDIRECTS

    response = get_document(uri, { 'Accept' => ACCEPT_HEADERS, 'User-Agent' => USER_AGENT, 'Date' => Time.current.httpdate },
                            timeout)

    if [301, 302, 307, 308].include?(response.code) && response.headers['location']
      return response unless follow_redirects?

      redirect_uri = redirect_target(uri, response)
      return nil unless redirect_uri && validate_url_for_ssrf!(redirect_uri)

      attempt_unsigned_request(redirect_uri, timeout, redirect_depth: redirect_depth + 1)
    else
      @final_uri = uri
      record_status(uri, response)
      response
    end
  end

  # 1回だけGETする(転送は呼び出し側で追う)。確かめたアドレスへ接続し、本文は上限までしか読まない
  # (Mastodonの body_with_limit と同じ。上限はMastodonの1MBの2倍)
  def get_document(uri, headers, timeout)
    OutboundHttp.get(uri, headers: headers, open_timeout: timeout, read_timeout: timeout,
                          max_body_size: OutboundHttp::DEFAULT_MAX_BODY_SIZE)
  end

  # fetch_verified の取り直し中はリダイレクトを追わない
  def follow_redirects?
    @follow_redirects != false
  end

  # リダイレクト先。Locationは相対パスでもよい(RFC 9110)ので、要求したURLを基準に絶対URLにする
  def redirect_target(uri, response)
    URI.join(uri.to_s, response.headers['location'].to_s).to_s
  rescue URI::Error
    Rails.logger.warn "⚠️ Invalid redirect location from #{uri}: #{response.headers['location']}"
    nil
  end

  # 署名要求のハンドリング
  def handle_signature_requirement(uri, domain, response, timeout)
    Rails.logger.info "🔐 #{response.code} received, retrying with HTTP signature for #{domain}"
    signing_actor = Actor.find_by(local: true)
    return nil unless signing_actor

    result = fetch_with_signature(uri, signing_actor, timeout)
    # 署名付きで実際に取得できた場合のみ「署名必須ドメイン」として学習する。
    # 一過性の500等で誤って学習し、以後常に署名付き送信になるのを防ぐ。
    learn_signature_requirement(domain) if result
    result
  end

  # 署名が必要なドメインかチェック
  def signature_required_for_domain?(domain)
    return false unless domain

    cache_key = "activitypub:signature_required:#{domain}"
    Rails.cache.read(cache_key) == true
  end

  # 署名要求を学習してキャッシュに保存
  def learn_signature_requirement(domain)
    return unless domain

    cache_key = "activitypub:signature_required:#{domain}"
    Rails.cache.write(cache_key, true, expires_in: 30.days)
    Rails.logger.info "📚 Learned signature requirement for domain: #{domain}"
  end

  # レスポンスがHTTP署名を要求しているかチェック
  def requires_signature?(response)
    # 認証・認可エラー（401, 403）は署名要求として扱う。
    # さらに 500 も対象にする: Threads(threads.net)は authorized-fetch 未署名リクエストに
    # 対して 401/403 ではなく 500 を返すため。誤学習は handle_signature_requirement 側の
    # 「署名成功時のみ学習」でガードする（一過性の500では学習しない）。
    return true if [401, 403, 500].include?(response.code.to_i)

    # WWW-Authenticate ヘッダーで署名を要求している場合
    auth_header = response.headers['WWW-Authenticate']
    return true if auth_header&.include?('Signature')

    # ActivityPubリクエストに対してHTMLが返された場合
    if response.success? && html_response_to_activitypub_request?(response)
      Rails.logger.info '🔍 HTML response detected for ActivityPub request - likely requires signature'
      return true
    end

    # その他の署名要求指示
    false
  end

  # ActivityPubリクエストに対してHTMLが返されたかチェック
  def html_response_to_activitypub_request?(response)
    content_type = response.headers['content-type']&.downcase || ''

    # HTMLコンテンツタイプ
    return true if content_type.include?('text/html')

    # Content-Typeが不明だがHTMLドキュメントの開始タグがある場合
    response.body.to_s.byteslice(0, 1024).b.match?(/\A\s*(?:<!DOCTYPE|<html|<HTML)/)
  end

  def fetch_with_signature(uri, signing_actor, timeout, redirect_depth: 0)
    return nil unless validate_url_for_ssrf!(uri)
    return nil if redirect_depth > SAFE_GET_MAX_REDIRECTS

    # 署名付きリクエストではリダイレクトを無効にする（署名が無効になるため）
    response = get_document(uri, signed_get_headers(uri, signing_actor), timeout)

    # リダイレクトの場合はLocationヘッダーで再試行
    if [301, 302, 307, 308].include?(response.code) && response.headers['location']
      return nil unless follow_redirects?

      redirect_uri = redirect_target(uri, response)
      return nil unless redirect_uri

      Rails.logger.info "🔀 Following redirect to: #{redirect_uri}"
      return fetch_with_signature(redirect_uri, signing_actor, timeout, redirect_depth: redirect_depth + 1)
    end

    record_status(uri, response)
    return nil unless response.success?

    @alternate_uris = alternate_document_uris(uri, response, signed: true)
    return nil if @alternate_uris.any?

    # 署名しても普通のWebページが返るURLは、ActivityPubの文書ではない
    # (アプリが投稿内のリンクを検索して、他サーバの投稿か確かめるときなど)
    if html_response_to_activitypub_request?(response)
      Rails.logger.info "ℹ️ Not an ActivityPub document (got a web page): #{uri}"
      return nil
    end
    return nil unless activitypub_document?(uri, response)

    @final_uri = uri
    JSON.parse(response.body)
  rescue StandardError => e
    @network_failure = transient_network_error?(e)
    log_fetch_failure(uri, e)
    nil
  end

  # ActivityPubの文書として受け入れてよいContent-Typeか(Mastodonと同じ判定)
  def activitypub_document?(uri, response)
    return true if ActivityPubContentType.acceptable?(response.headers['content-type'])

    Rails.logger.warn "🛡️ Rejected #{uri}: not an ActivityPub content type (#{response.headers['content-type'].inspect})"
    false
  end

  def signed_get_headers(uri, signing_actor)
    date = Time.current.httpdate
    headers = { 'Accept' => ACCEPT_HEADERS, 'User-Agent' => USER_AGENT, 'Date' => date,
                'Host' => OutboundHttp.host_header(uri) }

    # GETリクエスト用のHTTP署名を生成（content-typeを除外）
    signature = generate_get_signature(uri, date, signing_actor)
    headers['Signature'] = signature if signature
    headers
  end

  def generate_get_signature(url, date, actor)
    uri = URI(url)

    # GETリクエスト用の署名対象文字列（content-typeを除外）。(request-target) は実際に送る
    # パスとクエリ(Mastodonと同じ)。クエリを落とすと、ページ付きのコレクションなどで署名が合わない。
    # Accept は送るが署名には入れない(Mastodonと同じ)。途中のCDNが Accept を書き換えると、署名が合わなくなる
    signing_string = [
      "(request-target): get #{uri.request_uri}",
      "host: #{OutboundHttp.host_header(uri)}",
      "date: #{date}"
    ].join("\n")

    private_key = actor.private_key_object
    return nil unless private_key

    signature = private_key.sign(OpenSSL::Digest.new('SHA256'), signing_string)
    encoded_signature = Base64.strict_encode64(signature)

    signature_params = [
      "keyId=\"#{actor.ap_id}#main-key\"",
      'algorithm="rsa-sha256"',
      'headers="(request-target) host date"',
      "signature=\"#{encoded_signature}\""
    ]

    signature_params.join(',')
  rescue StandardError => e
    Rails.logger.error "❌ Failed to generate GET signature: #{e.class}: #{e.message}"
    nil
  end
end
