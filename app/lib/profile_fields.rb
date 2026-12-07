# frozen_string_literal: true

# このサーバのアカウントの補足情報(プロフィールの項目)の上限と、送られた値を保存する形にする処理。
# クライアントには configuration.accounts の max_profile_fields・profile_field_name_limit・
# profile_field_value_limit で知らせる。他サーバのアカウントの補足情報には使わない
module ProfileFields
  # 数の上限。設定画面で入れられる数と同じ。Mastodonは4(Account::DEFAULT_FIELDS_SIZE)。
  # 超える数を保存しようとしたら、保存を断る(Actorの検証。Mastodonと同じ)
  MAX_FIELDS = 5
  # 名前・値の長さの上限(Mastodonの Account::Field::MAX_CHARACTERS_LOCAL と同じ)
  MAX_CHARACTERS = 255

  # 送られた項目(name・value を持つものの並びか、添字をキーにしたハッシュ)を、保存するJSONにする。
  # 名前と値は、前後の空白を除いて上限の長さで切る(Mastodonの Account::Field#sanitize と同じ)。
  # 名前も値も空の項目は捨てる。1つも残らなければnil
  def self.serialize(submitted)
    fields = entries(submitted).filter_map do |entry|
      next unless entry.respond_to?(:key?)

      field = { 'name' => text(entry, :name), 'value' => text(entry, :value) }
      field if field.values.any?(&:present?)
    end
    fields.presence&.to_json
  end

  # 保存してあるJSONの、項目の数。読めない値・並びでない値は0
  def self.count(json)
    return 0 if json.blank?

    fields = JSON.parse(json)
    fields.is_a?(Array) ? fields.size : 0
  rescue JSON::ParserError
    0
  end

  def self.entries(submitted)
    if submitted.is_a?(Array) then submitted
    elsif submitted.respond_to?(:values) then submitted.values
    else []
    end
  end
  private_class_method :entries

  def self.text(entry, key)
    (entry[key] || entry[key.to_s]).to_s.strip.slice(0, MAX_CHARACTERS)
  end
  private_class_method :text
end
