# frozen_string_literal: true

require 'strscan'

# 受け取った署名のヘッダの読み方(旧draft形式の Signature と、RFC 9421 の Signature-Input)。
# だれの鍵で確かめるかの振り分け(ActivityPubVerification)と検証(HttpSignatureVerifier)が、同じ読み方を使う
module SignatureHeaderParser
  # 旧draft形式のパラメータ。値は引用符付きの文字列か、引用符なしのトークン
  # (hs2019の created / expires は created=1402170695 のような整数)。MastodonのSignatureParserと同じ
  DRAFT_TOKEN = /[0-9a-zA-Z!#$%&'*+.^_`|~-]+/
  DRAFT_PARAM = /(#{DRAFT_TOKEN})\s*=\s*(?:"((?:[^\\"]|\\.)*)"|(#{DRAFT_TOKEN}))/

  # RFC 8941(Structured Field Values)のキー・文字列・パラメータの値
  SF_KEY = /[a-z*][a-z0-9_\-.*]*/
  SF_STRING = /"(?:[\x20-\x21\x23-\x5b\x5d-\x7e]|\\[\\"])*"/
  SF_BARE_ITEM = /#{SF_STRING}|-?\d+(?:\.\d+)?|:[A-Za-z0-9+\/=]*:|\?[01]|[A-Za-z*][!\#$%&'*+\-.^_`|~0-9A-Za-z:\/]*/

  module_function

  # 署名に使われた鍵のID。RFC 9421の署名(Signature-Inputヘッダがある)では、その keyid パラメータ。
  # 旧draft形式では、Signatureヘッダの keyId
  def key_id(signature:, signature_input:)
    return parse_signature_input(signature_input)&.dig(:keyid) if signature_input.present?

    parse_draft_signature(signature)['keyId']
  end

  # 旧draft形式の Signature ヘッダ: keyId="...",algorithm="...",headers="...",signature="..."
  # 同じパラメータが2回以上あれば、どちらを使うかで読み手ごとに結果が変わるので断る(Mastodonと同じ)
  def parse_draft_signature(header)
    header = header.to_s
    return {} unless header.valid_encoding?

    header.scan(DRAFT_PARAM).each_with_object({}) do |(key, quoted, token), params|
      raise ActivityPub::DuplicateSignatureParameterError if params.key?(key)

      params[key] = quoted || token
    end
  end

  # RFC 9421 の Signature-Input ヘッダ: sig1=("@method" "@target-uri" ...);created=...;keyid="...";alg="..."
  # RFC 8941 の辞書として読む。重なりの扱いは Mastodon(linzer)と同じ:
  # - 同じラベルが重なったら、後のものを使う。違うラベルが2つ以上あれば、どれを確かめるか決められないので読まない
  # - 同じパラメータが重なったら、位置は最初のまま、値は後のものにする。署名ベースの "@signature-params" の行
  #   (params_raw)も、そうまとめた形を RFC 8941 の決まった書き方で作る。重なりが無ければ、受け取った文字のまま
  # - 同じコンポーネントが重なっていれば読まない
  # 読めなければ nil
  def parse_signature_input(header)
    header = header.to_s
    return nil unless header.valid_encoding?

    members = scan_signature_inputs(StringScanner.new(header.strip))
    return nil unless members && members.size == 1

    label, member = members.first
    return nil if member[:components].empty?

    params = member[:params]
    { label: label, params_raw: member[:raw], components: member[:components],
      keyid: unquote_sf_string(params['keyid']), created: sf_integer(params['created']),
      expires: sf_integer(params['expires']), alg: unquote_sf_string(params['alg']) }
  end

  # 辞書の各要素(ラベル=内側のリスト)。同じラベルは、後のもので置き換える
  def scan_signature_inputs(scanner)
    members = {}
    until scanner.eos?
      label = scanner.scan(SF_KEY)
      return nil unless label && scanner.skip(/=/)

      member = scan_inner_list(scanner)
      return nil unless member

      members[label] = member
      scanner.skip(/[ \t]*/)
      break if scanner.eos?
      return nil unless scanner.skip(/,[ \t]*/) && !scanner.eos?
    end
    members
  end

  # ("@method" "@target-uri" ...) と、それに続くパラメータ。
  # 名前とパラメータ(順は問わない)が同じコンポーネントが重なっていれば読まない(linzer と同じ)。
  # components には名前だけを入れる。コンポーネントに付いたパラメータ("content-digest";sf など)は確かめに使わない
  def scan_inner_list(scanner)
    start = scanner.pos
    return nil unless scanner.skip(/\(/)

    items = []
    until scanner.skip(/ *\)/)
      scanner.skip(/ */)
      component = scanner.scan(SF_STRING)
      component_pairs = component && scan_sf_parameters(scanner)
      return nil unless component_pairs && scanner.check(/[ )]/)

      items << [unquote_sf_string(component), component_pairs.to_h]
    end
    return nil unless items.map { |name, params| [name, canonical_sf_parameters(params)] }.uniq.size == items.size

    pairs = scan_sf_parameters(scanner)
    return nil unless pairs

    # to_h は、同じキーの位置を最初のまま、値を後のものにする
    params = pairs.to_h
    raw = params.size == pairs.size ? scanner.string[start...scanner.pos] : serialize_inner_list(items, params)
    { components: items.map(&:first), params: params, raw: raw }
  end

  # linzer と同じく、読んだ値から RFC 8941 の決まった書き方で作り直す
  def serialize_inner_list(items, params)
    list = items.map { |name, component_params| serialize_sf_string(name) + serialize_sf_parameters(component_params) }
    "(#{list.join(' ')})#{serialize_sf_parameters(params)}"
  end

  # ;key=value の並びを [キー, 値] の組で返す。値は書かれたままの文字(値の無いキーは true)
  def scan_sf_parameters(scanner)
    pairs = []
    while scanner.skip(/; */)
      key = scanner.scan(SF_KEY)
      return nil unless key

      value = scanner.skip(/=/) ? scanner.scan(SF_BARE_ITEM) : true
      return nil unless value

      pairs << [key, value]
    end
    pairs
  end

  def serialize_sf_parameters(params)
    canonical_sf_parameters(params).map { |key, value| value == true ? ";#{key}" : ";#{key}=#{value}" }.join
  end

  # パラメータの値を、RFC 8941 の決まった書き方にする(?1 は値の無いキーと同じ、created=007 は 7 など)
  def canonical_sf_parameters(params)
    params.transform_values { |value| canonical_sf_bare_item(value) }
  end

  def canonical_sf_bare_item(raw)
    case raw
    when true, '?1' then true
    when /\A-?\d+\z/ then Integer(raw, 10).to_s
    when /\A-?\d+\.\d+\z/ then Float(raw).round(3, half: :even).to_s
    else raw
    end
  end

  def serialize_sf_string(value)
    %("#{value.gsub(/[\\"]/) { "\\#{it}" }}")
  end

  def unquote_sf_string(raw)
    raw[1...-1].gsub(/\\([\\"])/, '\1') if raw.is_a?(String) && raw.start_with?('"')
  end

  def sf_integer(raw)
    raw.to_i if raw.is_a?(String) && raw.match?(/\A-?\d+\z/)
  end
end
