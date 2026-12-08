# frozen_string_literal: true

require 'nokogiri'

# プロフィールの補足情報のリンクの持ち主を確かめる(MastodonのVerifyLinkServiceと同じ)。
# リンク先のページを取り、a か link の rel="me" がアカウントのプロフィールのURL(Actor#profile_link_back)を
# 指していれば、その欄に確かめた時刻(verified_at)を書く。rel="me" のリンクが別のURLなら、その先頭のリンクが
# 転送でプロフィールのURLへ向かうかも確かめる。確かめられなかった欄は、確かめていない欄のまま。
# 取得は転送の各段で内部のアドレスを確かめ(SsrfProtection)、本文は先頭の上限までしか読まない
class ProfileLinkVerifier
  include SsrfProtection

  # 他サーバのアカウントを取り込み・更新してから確かめるまでに待つ長さの上限。でたらめな長さだけ待ち、
  # 続けて届いた更新の確かめを1つにまとめる(Mastodonの ActivityPub::ProcessAccountService::VERIFY_DELAY と同じ)
  REMOTE_DELAY = 10.minutes
  # 他サーバのアカウントの同じリンクを、次に取りに行けるまでの間隔。確かめられなかったリンクは、
  # 更新が何度届いても、この間は取りに行かない。確かめた結果も、この間を過ぎたら、次の更新のときに確かめ直す
  REMOTE_RETRY_INTERVAL = 1.day
  # ページは先頭のここまでを読む(Mastodonの truncated_body の1MBの2倍)
  MAX_BODY_SIZE = 2.megabytes
  # HTMLの空白(rel の値の区切り)
  HTML_WHITESPACE = /[ \t\n\f\r]+/

  # 確かめが要る欄があれば、ジョブで確かめる。このサーバのアカウントは保存のたびにすぐ確かめる
  # (Mastodonの UpdateAccountService#check_links と同じ)。他サーバのアカウントは、取りに行ける欄があるときだけ、
  # 少し待ってから確かめる。ジョブを積めなくても、呼び出し元の処理は止めない
  def self.verify_later(actor)
    return unless actor&.persisted?

    pending = pending(actor)
    return if pending.empty?

    if actor.local?
      VerifyProfileLinksJob.perform_later(actor.id)
    elsif pending.any? { |_value, url| !Rails.cache.exist?(remote_attempt_key(actor, url)) }
      VerifyProfileLinksJob.set(wait: rand(REMOTE_DELAY)).perform_later(actor.id)
    end
  rescue StandardError => e
    Rails.logger.error "Failed to enqueue profile link verification for actor #{actor&.id}: #{e.message}"
  end

  # 確かめが要る欄。他サーバのアカウントは、REMOTE_RETRY_INTERVAL より前に確かめた欄も確かめ直す
  # (Mastodonは更新を受けるたびに結果を捨てて確かめ直す。ここでは、間隔を過ぎた結果だけを確かめ直す)
  def self.pending(actor)
    ProfileLink.pending(actor, recheck_before: recheck_before(actor))
  end

  def self.recheck_before(actor)
    REMOTE_RETRY_INTERVAL.ago unless actor.local?
  end

  # 取りに行った印は、アカウント・リンク・比べるURLごと。比べるURLが変われば、間隔を待たずに確かめ直せる
  def self.remote_attempt_key(actor, url)
    "profile_link_check:#{actor.id}:#{Digest::SHA256.hexdigest("#{url} #{actor.profile_link_back}")}"
  end

  # 確かめが要る欄を確かめ、確かめられた欄に時刻を書く。他サーバのアカウントで確かめ直した欄は、
  # 確かめられなければ結果を外す。同じURLの欄が複数あっても、取りに行くのは1回
  def verify(actor)
    link_back = actor.profile_link_back
    return if link_back.blank?

    results = {}
    verified = []
    failed = []
    self.class.pending(actor).each do |value, url|
      results[url] = (link_back_present?(url, link_back) if attempt?(actor, url)) unless results.key?(url)
      verified << value if results[url] == true
      failed << value if results[url] == false
    end
    record(actor, link_back, verified, failed) if verified.any? || failed.any?
  end

  private

  # 他サーバのアカウントのリンクは、間隔を空けてしか取りに行かない
  def attempt?(actor, url)
    return true if actor.local?

    Rails.cache.write(self.class.remote_attempt_key(actor, url), true, expires_in: REMOTE_RETRY_INTERVAL, unless_exist: true)
  end

  # 取りに行っている間に補足情報が変わっていても、同じ値のまま残っている欄にだけ書く。比べるURLが変わっていれば
  # 書かない。確かめた結果は連合で送らないので、プロフィールの更新(Update)は配らない。updated_at も動かさない
  def record(actor, link_back, verified, failed)
    actor.reload
    return unless actor.profile_link_back == link_back

    json = ProfileLink.record(actor.fields, verified: verified, failed: failed, time: Time.now.utc.iso8601(3),
                                            recheck_before: self.class.recheck_before(actor))
    actor.update_columns(fields: json) unless json == actor.fields
  end

  def link_back_present?(url, link_back)
    body = fetch_page(url)
    return false if body.blank?

    links = me_links(body)
    if links.any? { |link| link['href']&.downcase == link_back.downcase }
      true
    elsif links.empty?
      false
    else
      redirects_back?(links.first['href'], link_back)
    end
  rescue *OutboundHttp::NETWORK_ERRORS, Addressable::URI::InvalidURIError => e
    Rails.logger.info "Could not verify profile link #{url}: #{e.class}: #{e.message}"
    false
  end

  # 転送は追う。成功でも200以外の応答は使わない(Mastodonと同じ)
  def fetch_page(url)
    response = ssrf_safe_get(url, headers: { 'Accept' => 'text/html' }, max_body_size: MAX_BODY_SIZE, truncate: true)
    response.body if response&.code == 200
  end

  # rel に me を含む a・link を、文書の順に
  def me_links(body)
    Nokogiri::HTML5(html_text(body)).css('a[rel], link[rel]').select do |element|
      element['rel'].to_s.downcase.split(HTML_WHITESPACE).include?('me')
    end
  rescue ArgumentError
    # 入れ子が深すぎるなど、解析の上限に当たった
    []
  end

  # 途中で切った本文は、文字の途中で終わりうる。文字にできないバイトは置き換えて読む。
  # 文字コードを名乗らない本文・変換できない文字コードの本文は、UTF-8として読む(タグとURLはASCIIの範囲)
  def html_text(body)
    text = body.encoding == Encoding::BINARY ? body : body.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    text.dup.force_encoding(Encoding::UTF_8).scrub
  rescue EncodingError
    body.dup.force_encoding(Encoding::UTF_8).scrub
  end

  # rel="me" のリンクの先が、転送でプロフィールのURLへ向かうか。転送は1段だけ見る(Mastodonの link_redirects_back? と同じ)
  def redirects_back?(test_url, link_back)
    return false if test_url.blank? || !ssrf_safe_url?(test_url)

    OutboundHttp.request(:head, test_url).headers['location'] == link_back
  end
end
