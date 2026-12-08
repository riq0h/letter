# frozen_string_literal: true

# プロフィールの補足情報のうち、値がリンク1つだけの欄の持ち主の確認(rel="me")に使う決まり。
# 確かめた欄は、補足情報のJSONの verified_at に確かめた時刻を持つ(MastodonのAccount::Fieldと同じ)。
# 他サーバのアカウントの verified_at は連合で受け取らず(Mastodonも送らない)、こちらで確かめる。
# ページを取りに行って確かめるのは ProfileLinkVerifier
module ProfileLink
  # 確かめるのはhttpsのリンクだけ(Mastodonの Account::Field::ACCEPTED_SCHEMES と同じ)
  ACCEPTED_SCHEMES = %w[https].freeze
  # 値全体が1つのURL(空白を含まない)のときだけ、リンクにして出す
  LINK_VALUE = /\Ahttps?:\/\/\S+\z/
  # URLの先頭のうち、表示では隠す部分と、表示する長さ(MastodonのTextFormatterと同じ)
  LINK_PREFIX = /\Ahttps?:\/\/(www\.)?/
  LINK_DISPLAY_LENGTH = 30

  module_function

  # Mastodonの TextFormatter.shortened_link と同じ形のリンク。他サーバへ出す値と、APIの表示の元にする。
  # Mastodonは、値がリンク1つだけで、その文字列全体がhrefと一致するときに限って、リンク先のrel="me"を
  # 確かめて認証済みにする。先頭のスキームと長すぎる末尾はinvisibleのspanで隠し、表示は短いまま保つ
  def shortened_html(url)
    prefix = url[LINK_PREFIX]
    display = url[prefix.length, LINK_DISPLAY_LENGTH]
    suffix = url[(prefix.length + LINK_DISPLAY_LENGTH)..].to_s
    if suffix.length == 1
      display += suffix
      suffix = ''
    end

    %(<a href="#{CGI.escapeHTML(url)}" target="_blank" rel="nofollow noopener me" translate="no">) +
      %(<span class="invisible">#{CGI.escapeHTML(prefix)}</span>) +
      %(<span class="#{'ellipsis' if suffix.present?}">#{CGI.escapeHTML(display)}</span>) +
      %(<span class="invisible">#{CGI.escapeHTML(suffix)}</span></a>)
  end

  # 保存する補足情報(JSON)の各欄に、前の補足情報で同じ値の欄が持っていた verified_at を引き継ぐ。
  # 値の変わった欄・新しい欄は、確かめていない欄になる(Mastodonの Account#fields_attributes= と同じ)
  def carry_over(previous_json, json)
    fields = parse(json)
    previous = parse(previous_json)&.select { |item| verified_at(item).present? }
    return json if fields.nil? || previous.blank?

    carried = false
    fields.each do |field|
      next if verified_at(field).present?

      found = previous.find { |item| item['value'] == field['value'] }
      next unless found

      field['verified_at'] = verified_at(found)
      carried = true
    end
    carried ? fields.to_json : json
  end

  # どの欄からも確かめた結果を外したJSON。外す欄が無ければ json のまま
  def unmark(json)
    fields = parse(json)
    marked = fields&.select { |field| verified_at(field).present? }
    return json if marked.blank?

    marked.each { |field| field.except!('verified_at', 'verifiedAt') }
    fields.to_json
  end

  # 確かめが要る欄のうち、確かめられるリンクの欄の [値, URL] の並び。確かめが要るのは、まだ確かめていない欄
  # (Mastodonの Account::Field#requires_verification? が真になる欄)と、recheck_before を渡したときは、
  # それより前に確かめた欄
  def pending(actor, recheck_before: nil)
    (parse(actor.fields) || []).filter_map do |field|
      next if verified_at(field).present? && !(recheck_before && verified_before?(field, recheck_before))

      url = url_for(field['value'], local: actor.local?)
      [field['value'], url] if verifiable?(url)
    end
  end

  # 確かめた結果を書いたJSON。verified の値の欄には確かめた時刻を書き、failed の値の欄のうち
  # recheck_before より前に確かめた欄からは結果を外す。書き換える欄が無ければ json のまま
  def record(json, verified:, time:, failed: [], recheck_before: nil)
    fields = parse(json)
    return json if fields.nil?

    changed = false
    fields.each do |field|
      if verified.include?(field['value'])
        field.delete('verifiedAt')
        field['verified_at'] = time
        changed = true
      elsif recheck_before && failed.include?(field['value']) && verified_at(field).present? &&
            verified_before?(field, recheck_before)
        field.except!('verified_at', 'verifiedAt')
        changed = true
      end
    end
    changed ? fields.to_json : json
  end

  # 確かめに行くURL。このサーバのアカウントは値そのもの。他サーバのアカウントは、前後の空白を除いた値が
  # リンク1つだけで、その文字がhrefと同じときのhref(Mastodonの Account::Field#value_for_verification と同じ)
  def url_for(value, local:)
    local ? value.to_s : url_in_html(value.to_s.strip)
  end

  # https で、利用者の情報を含まず、ホストとパスが正規化済みの形のURLか(IDNのホストは確かめない)。
  # Mastodonの Account::Field#verifiable? と同じ
  def verifiable?(url)
    return false if url.blank?

    uri = Addressable::URI.parse(url)
    ACCEPTED_SCHEMES.include?(uri.scheme) && uri.user.nil? && uri.password.nil? && uri.host.present? &&
      uri.normalized_host == uri.host && (uri.path.empty? || uri.path == uri.normalized_path)
  rescue Addressable::URI::InvalidURIError, ArgumentError, TypeError
    false
  end

  def verified_at(field)
    field['verified_at'] || field['verifiedAt']
  end

  # time より前に確かめた欄か。時刻として読めない値は、前に確かめたものとみなす
  def verified_before?(field, time)
    Time.iso8601(verified_at(field).to_s) < time
  rescue ArgumentError
    true
  end

  def parse(json)
    return nil if json.blank?

    fields = JSON.parse(json)
    fields.grep(Hash) if fields.is_a?(Array)
  rescue JSON::ParserError, TypeError
    nil
  end

  def url_in_html(value)
    doc = Nokogiri::HTML5.fragment(value)
    return nil if doc.children.size != 1

    element = doc.children.first
    return nil if element.name != 'a' || element['href'] != element.text

    element['href']
  rescue ArgumentError
    # 入れ子が深すぎるなど、解析の上限に当たった
    nil
  end
  private_class_method :verified_before?, :parse, :url_in_html
end
