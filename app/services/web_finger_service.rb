# frozen_string_literal: true

class WebFingerService
  include ActivityPubHelper
  include SsrfProtection

  def fetch_actor_data(acct_uri)
    # acct: URIからユーザ名とドメインを抽出
    username, domain = parse_acct_uri(acct_uri)
    return nil unless username && domain

    # WebFingerデータを取得
    webfinger_data = fetch_webfinger(username, domain)
    return nil unless webfinger_data

    # ActivityPubアクターURIを抽出
    actor_uri = extract_actor_uri(webfinger_data)
    return nil unless actor_uri

    # ActivityPubアクターデータを取得
    fetch_activitypub_object(actor_uri)
  end

  # WebFingerの答え。subject は応答が名乗る acct(無ければnil)、actor_uri はアクターへのリンク
  Answer = Struct.new(:subject, :actor_uri)

  # user@domain をWebFingerで引き、答え(応答が名乗る subject と、アクターの id)を返す。アクターの文書は取りに行かない。
  # 応答が無い・アクターへのリンクが無いときは nil
  def lookup(username, domain)
    webfinger_data = fetch_webfinger(username, domain)
    actor_uri = extract_actor_uri(webfinger_data)
    return nil unless actor_uri

    subject = webfinger_data['subject']
    Answer.new(subject.is_a?(String) ? subject : nil, actor_uri)
  end

  private

  def parse_acct_uri(acct_uri)
    identifier = AccountIdentifier.new_from_acct_uri(acct_uri)
    return nil unless identifier

    [identifier.username, identifier.domain]
  end

  def fetch_webfinger(username, domain)
    resource = AccountIdentifier.new(username, domain).to_webfinger_uri
    # resource はURLに入れておく(query: で渡すと、転送先のURLにも付け直されてしまう)
    webfinger_url = "https://#{domain}/.well-known/webfinger?#{URI.encode_www_form(resource: resource)}"

    response = ssrf_safe_get(webfinger_url, headers: { 'Accept' => 'application/jrd+json' }, timeout: 10)
    return nil unless response&.success?

    JSON.parse(response.body)
  rescue JSON::ParserError, *OutboundHttp::NETWORK_ERRORS => e
    # 相手のサーバが応答しない・壊れた応答を返した
    Rails.logger.warn "⚠️ WebFinger fetch failed for #{username}@#{domain}: #{e.class}: #{e.message}"
    nil
  rescue StandardError => e
    Rails.logger.error "❌ WebFinger fetch failed for #{username}@#{domain}: #{e.class}: #{e.message}"
    nil
  end

  # 応答の形が違う(links が配列でない・要素がハッシュでないなど)ときは、見つからなかったものとして扱う
  def extract_actor_uri(webfinger_data)
    links = webfinger_data['links'] if webfinger_data.is_a?(Hash)
    return nil unless links.is_a?(Array)

    # application/activity+json と application/ld+json の両方をサポート
    actor_link = links.find do |link|
      link.is_a?(Hash) && link['rel'] == 'self' &&
        (link['type'] == 'application/activity+json' ||
         link['type'].to_s.start_with?('application/ld+json'))
    end

    href = actor_link&.dig('href')
    return nil unless href.is_a?(String)

    # 取得先URLもSSRFチェック
    return nil unless validate_url_for_ssrf!(href)

    href
  end
end
