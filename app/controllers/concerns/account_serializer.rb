# frozen_string_literal: true

module AccountSerializer
  extend ActiveSupport::Concern
  include StatusSerializer
  include TextLinkingHelper

  private

  # 先読みをしたページ(preload_all_status_data・preload_account_data)では、同じアカウントを1回だけ組み立てて
  # 使い回す。タイムラインでは同じ人の投稿が何度も出るので、そのたびにプロフィールの無害化や画像のURLの
  # 解決をやり直さない。呼び出し側が項目を足しても他へ移らないよう、返すのは写し
  def serialized_account(account, is_self: false)
    cache = @serialized_account_cache if defined?(@serialized_account_cache)
    return build_serialized_account(account, is_self: is_self) if is_self || cache.nil? || account.id.nil?

    (cache[account.id] ||= build_serialized_account(account)).dup
  end

  # これ以降に組み立てたアカウントを使い回す(先読みを捨てるまで)
  def reuse_serialized_accounts
    @serialized_account_cache = {} unless defined?(@serialized_account_cache) && @serialized_account_cache
  end

  # nested: 引っ越し先(moved)として入れ子にするとき。入れ子は1段だけにする(MastodonのREST::AccountSerializerと同じ)
  def build_serialized_account(account, is_self: false, nested: false)
    result = basic_account_attributes(account)
             .merge(image_attributes(account))
             .merge(count_attributes(account))
             .merge(metadata_attributes)
             .merge(profile_tab_attributes(account))

    # アカウント固有のフラグを設定
    result[:suspended] = account.suspended? if account.respond_to?(:suspended?)
    # ハンドルを失ったアカウント(acct は「<id>@handle.invalid」)。Mastodonと同じく、そのときだけ載せる
    result[:invalid_handle] = true if account.respond_to?(:invalid_handle?) && account.invalid_handle?
    result[:roles] = account.admin? ? [{ id: '1', name: 'Admin', color: '' }] : [] if is_self

    result[:fields] = account_fields(account)
    result[:emojis] = account_emojis(account)
    if nested
      result.delete(:moved)
    else
      result[:moved] = moved_account(account)
    end

    result.merge!(self_account_attributes(account)) if is_self
    result
  end

  def basic_account_attributes(account)
    {
      id: account.id.to_s,
      username: account.username,
      acct: account_acct(account),
      display_name: sanitize_plain_text(account.display_name || account.username),
      locked: account.manually_approves_followers || false,
      # 自動のアカウント(Mastodonと同じくServiceとApplication)
      bot: %w[Service Application].include?(account.actor_type),
      discoverable: account.discoverable || false,
      group: account.actor_type == 'Group',
      created_at: account.created_at.iso8601,
      note: format_text_for_api(account.note || ''),
      url: account.public_url || account.ap_id || '',
      uri: account.ap_id || ''
    }
  end

  # 画像の説明(代替テキスト)は、無ければ空文字。停止中のアカウントでは出さない(MastodonのREST::AccountSerializerと同じ)
  def image_attributes(account)
    avatar = account.avatar_url || default_avatar_url
    header = account.header_url || default_header_url

    {
      avatar: avatar,
      avatar_static: avatar,
      avatar_description: account.suspended? ? '' : account.avatar_description.to_s,
      header: header,
      header_static: header,
      header_description: account.suspended? ? '' : account.header_description.to_s
    }
  end

  def count_attributes(account)
    {
      followers_count: account.followers_count || 0,
      following_count: account.following_count || 0,
      statuses_count: account.posts_count || 0,
      last_status_at: account_last_status_at(account)
    }
  end

  def metadata_attributes
    {
      noindex: false,
      suspended: false,
      moved: nil,
      roles: [],
      emojis: [],
      fields: []
    }
  end

  # プロフィールのタブの設定(Mastodon 4.6 以降。他サーバのアカウントは文書の showMedia などから)
  def profile_tab_attributes(account)
    { show_media: account.show_media, show_media_replies: account.show_media_replies, show_featured: account.show_featured }
  end

  # 引っ越し先のアカウント(確かめたもの)。元か引っ越し先が停止中なら出さない
  def moved_account(account)
    return nil if account.moved_to_actor_id.nil? || account.suspended?

    target = account.moved_to_actor
    return nil if target.nil? || target.suspended?

    preload_moved_account(target)
    build_serialized_account(target, nested: true)
  end

  # 先読みをしたページでは、最後の投稿の日時と絵文字を先読みのキャッシュから引くので、引っ越し先の分も足しておく
  def preload_moved_account(target)
    preload_last_status_at([target.id]) if defined?(@last_status_at_cache) && @last_status_at_cache
    return unless defined?(@account_emoji_cache) && @account_emoji_cache && respond_to?(:preload_account_emojis, true)

    preload_account_emojis([target])
  end

  def account_emojis(account)
    return [] if account.display_name.blank? && account.note.blank? && account.fields.blank?

    text_content = account_emoji_source_text(account)

    # 投稿と同様、emojis配列のshortcodeは本文表記(大文字小文字)を保持する。
    # クライアントは display_name / note / fields の :ShortCode: と emojis配列を
    # 大文字小文字を区別して照合するため、downcaseすると絵文字化されない。
    if defined?(@account_emoji_cache) && @account_emoji_cache
      # 同名絵文字は多数のサーバに存在するため、アカウントのドメインの版を最優先する
      # (先頭一致で選ぶと別サーバの版になり、その画像が消えていると表示名の絵文字が壊れる)
      emojis_for_tokens(text_content) do |key|
        candidates = @account_emoji_cache[:remote][key] || []
        (account.domain.present? && candidates.find { |e| e.domain == account.domain }) ||
          @account_emoji_cache[:local][key] || candidates.first
      end
    else
      by_code = EmojiPresenter.extract_emojis_from(text_content, domain: account.domain).index_by(&:shortcode)
      emojis_for_tokens(text_content) { |key| by_code[key] }
    end
  rescue StandardError => e
    Rails.logger.warn "Failed to serialize account emojis for actor #{account.id}: #{e.message}"
    []
  end

  # display_name / note / カスタムフィールド(name・value) を絵文字抽出用に連結
  def account_emoji_source_text(account)
    text_content = [account.display_name, account.note].compact.join(' ')
    return text_content if account.fields.blank?

    begin
      fields = JSON.parse(account.fields)
      field_text = fields.map { |f| [f['name'], f['value']].compact.join(' ') }.join(' ')
      "#{text_content} #{field_text}"
    rescue JSON::ParserError
      text_content
    end
  end

  def account_fields(account)
    return [] if account.fields.blank?

    begin
      fields = Array(JSON.parse(account.fields)).grep(Hash)
      fields.map do |field|
        {
          name: sanitize_field_name(field['name'] || ''),
          value: format_field_value_for_api(field['value'] || ''),
          verified_at: field['verified_at'] || field['verifiedAt']
        }
      end
    rescue JSON::ParserError
      []
    end
  end

  def account_acct(account)
    account.local? ? account.username : account.full_username
  end

  def account_last_status_at(account)
    return @last_status_at_cache[account.id] if defined?(@last_status_at_cache) && @last_status_at_cache

    ActivityPubObject.last_published_at_by_actor([account.id])[account.id]&.to_date&.iso8601
  end

  # 複数アカウントのlast_status_atを一括取得。同じリクエストで先に読んだアカウントは読み直さない
  def preload_last_status_at(actor_ids)
    return if actor_ids.blank?

    @last_status_at_cache = {} unless defined?(@last_status_at_cache) && @last_status_at_cache
    missing = actor_ids.uniq - @last_status_at_cache.keys
    return if missing.empty?

    found = ActivityPubObject.last_published_at_by_actor(missing)
    missing.each { |actor_id| @last_status_at_cache[actor_id] = found[actor_id]&.to_date&.iso8601 }
  end

  # 自分のアカウントにだけ付ける値(MastodonのCredentialAccountSerializerと同じ)。indexable(全文検索に
  # 載せてよいか)は自分のものだけを持っているので、ここで返す。
  # 投稿の既定値(privacy・sensitive・language・quote_policy)は、update_credentials で保存した設定。
  # state は、アカウントが使える状態か(Mastodon 5.0のCredentialAccountと同じ形)。このサーバには
  # メールの確認待ち・登録の承認待ちが無く、トークンの通ったアカウントは常にAPIを使えるので、決まった値を返す
  def self_account_attributes(account)
    {
      indexable: account.indexable || false,
      source: {
        privacy: account.setting('posting:default:visibility'),
        sensitive: account.setting('posting:default:sensitive') || false,
        language: account_language(account),
        quote_policy: account.setting('posting:default:quote_policy'),
        note: account.note || '',
        fields: account_source_fields(account),
        # 承認を待っているフォローリクエストの数(Mastodonと同じく40件まで数える)
        follow_requests_count: account.reverse_follows.where(accepted: false).limit(40).count,
        discoverable: account.discoverable || false,
        indexable: account.indexable || false
      },
      state: { functional: true, confirmed: true, approved: true, error_code: nil, error: nil }
    }
  end

  # 編集用の補足情報。クライアントはこれを編集欄の初期値にして送り返すので、
  # 表示用(account_fields)のようにHTMLにせず、保存した値をそのまま返す(Mastodonと同じ)
  def account_source_fields(account)
    return [] if account.fields.blank?

    Array(JSON.parse(account.fields)).grep(Hash).map do |field|
      { name: field['name'].to_s, value: field['value'].to_s, verified_at: field['verified_at'] || field['verifiedAt'] }
    end
  rescue JSON::ParserError
    []
  end

  # 新しい投稿の既定の言語。投稿に補う言語(ActivityPubObject#default_language)と同じ
  def account_language(account)
    account.setting('posting:default:language').presence || Rails.application.config.activitypub.default_locale
  end

  # 既定の画像も絶対URLで返す。相対URLは、クライアントが自分のオリジンで読もうとして壊れる
  def default_avatar_url
    "#{Rails.application.config.activitypub.base_url}/icon.png"
  end

  def default_header_url
    DefaultHeaderImage.url
  end

  def format_text_for_api(text)
    return '' if text.blank?

    if text.include?('<') && text.include?('>')
      StrictHtmlSanitizer.sanitize(text)
    else
      link_urls_in_plain_text(text)
    end
  end

  def format_field_value_for_api(value)
    return '' if value.blank?

    # まずブロック要素とinvisible spanを除去
    cleaned = sanitize_field_html(value)

    if cleaned.match?(/<a\s+[^>]*href=/i)
      # 既にHTMLリンクが含まれている場合は、許可リストで無害化して返す
      StrictHtmlSanitizer.sanitize(cleaned)
    elsif cleaned.match?(/\Ahttps?:\/\//)
      # プレーンURLの場合はリンク化
      domain = begin
        URI.parse(cleaned).host
      rescue StandardError
        cleaned
      end
      %(<a href="#{CGI.escapeHTML(cleaned)}" target="_blank" rel="nofollow noopener noreferrer me">#{CGI.escapeHTML(domain)}</a>)
    else
      # プレーンテキストの場合のみエスケープ
      CGI.escapeHTML(cleaned)
    end
  rescue URI::InvalidURIError
    CGI.escapeHTML(value)
  end

  # フィールド値からブロック要素とinvisible spanを除去し、インライン要素のみ残す
  def sanitize_field_html(value)
    return value unless value.include?('<')

    # invisible spanを除去
    result = value.gsub(/<span class="invisible">[^<]*<\/span>/, '')

    # ellipsis spanの中身だけ残す
    result = result.gsub(/<span class="ellipsis">([^<]*)<\/span>/, '\1')

    # ブロック要素のタグを除去（中身は保持）
    result = result.gsub(/<\/?(?:p|div|section|article|blockquote|pre|ul|ol|li|h[1-6])\b[^>]*>/i, '')

    # 連続する空白・改行を整理
    result.strip.gsub(/\n+/, ' ').gsub(/\s{2,}/, ' ')
  end

  # プレーンテキスト用サニタイズ（display_name、フィールド名など）
  # カスタム絵文字の<img>タグを:shortcode:に変換してからHTMLタグを除去
  def sanitize_plain_text(text)
    return text unless text.include?('<')

    preserved = convert_emoji_html_to_shortcode(text)
    ActionController::Base.helpers.strip_tags(preserved).strip
  end

  alias sanitize_field_name sanitize_plain_text
end
