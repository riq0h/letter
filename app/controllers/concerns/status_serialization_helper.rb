# frozen_string_literal: true

module StatusSerializationHelper
  extend ActiveSupport::Concern
  include AccountSerializer
  include MediaSerializer
  include MentionTagSerializer
  include TextLinkingHelper
  include StatusSerializer
  include PollSerializer
  include StatusFiltering

  # APIで返すリンクに付ける属性。StrictHtmlSanitizerが保存済みのリンクに付けるものとそろえる
  API_LINK_ATTRIBUTES = 'rel="nofollow noopener" target="_blank"'
  API_TAG_LINK_ATTRIBUTES = 'rel="tag nofollow noopener" target="_blank"'

  # 先読みしたものを置くインスタンス変数。1つのインスタンスで別々の出来事を直列化するときは、出来事ごとに捨てる
  PRELOADED_STATUS_DATA = %i[
    @reply_to_cache @reply_to_fallback_cache @favourited_ids @reblogged_ids @bookmarked_ids @pinned_ids @author_pinned_ids @quoted_ids
    @muted_conversation_keys @quote_cache @quotes_count_cache @link_preview_cache @mentions_cache @emoji_cache
    @account_emoji_cache @last_status_at_cache @serialized_account_cache
  ].freeze

  private

  # shallow_quote: 引用元として出す投稿か。その中の引用は状態と引用元のidだけにして、入れ子を1段で止める
  def serialized_status(status, shallow_quote: false)
    # moshidonクライアント互換性のための堅牢なStatus serialization
    return default_status_structure unless status

    begin
      base_status_data(status)
        .merge(interaction_data(status))
        .merge(content_data(status, shallow_quote: shallow_quote))
        .merge(metadata_data(status))
    rescue StandardError => e
      Rails.logger.error "💥 Failed to serialize status #{status.id}: #{e.class}: #{e.message}"
      Rails.logger.error e.backtrace.first(5).join("\n") if e.backtrace
      minimal_status_structure(status)
    end
  end

  # 直列化できなかった投稿は、本物のidと作者だけを入れた本文の無い形で返す。偽のid('0')や空のaccountを
  # 返すと、同じidの投稿が並んだり作者の無い投稿になったりして、クライアントの表示やキャッシュが壊れる。
  # 作者も直列化できなければ、例外をそのまま上げる
  def minimal_status_structure(status)
    default_status_structure.merge(
      id: status.id.to_s,
      created_at: (status.published_at || status.created_at || Time.current).iso8601,
      uri: status.ap_id.to_s,
      url: fallback_status_url(status),
      visibility: status.visibility.presence || 'public',
      account: serialized_account(status.actor)
    )
  end

  # 最小の形の url も、ほかの投稿と同じ形(このサーバの投稿は /@名前/<id>)にする。作れなければ id を使う
  def fallback_status_url(status)
    status.public_url.presence || status.ap_id.to_s
  rescue StandardError
    status.ap_id.to_s
  end

  def base_status_data(status)
    {
      id: status.id.to_s,
      created_at: status.published_at&.iso8601 || status.created_at.iso8601,
      edited_at: status.edited_at&.iso8601,
      uri: status.ap_id,
      url: status.public_url || status.ap_id,
      visibility: status.visibility || 'public',
      language: status.language,
      sensitive: status.sensitive?
    }
  end

  def interaction_data(status)
    {
      in_reply_to_id: in_reply_to_id(status),
      in_reply_to_account_id: in_reply_to_account_id(status),
      replies_count: status.replies_count || 0,
      reblogs_count: status.reblogs_count || 0,
      favourites_count: status.favourites_count || 0,
      favourited: favourited_by_current_user?(status),
      reblogged: reblogged_by_current_user?(status),
      muted: muted_by_current_user?(status),
      bookmarked: bookmarked_by_current_user?(status),
      pinned: pinned_by_current_user?(status),
      quoted: quoted_by_current_user?(status),
      quotes_count: quotes_count_for(status),
      quote_approval: quote_approval_data(status),
      filtered: serialized_filter_results(status),
      application: status.local? ? { name: 'letter', website: nil } : nil
    }
  end

  def content_data(status, shallow_quote: false)
    # API用: メンション・URLリンク化、絵文字はショートコード形式で保持
    linked_content = parse_content_for_api_with_mentions(status)

    {
      spoiler_text: status.summary || '',
      content: linked_content,
      account: serialized_account(status.actor),
      reblog: nil,
      quote: build_quote_data(status, shallow: shallow_quote)
    }
  end

  def metadata_data(status)
    # moshidonが要求する必須配列フィールドを確実に提供
    {
      media_attachments: ensure_array(serialized_media_attachments(status)),
      mentions: ensure_array(serialized_mentions(status)),
      tags: ensure_array(serialized_tags(status)),
      emojis: ensure_array(serialized_emojis(status)),
      card: serialize_preview_card(status),
      poll: serialize_poll(status)
    }
  end

  def in_reply_to_id(status)
    reply_info = find_reply_to_info(status)
    reply_info&.dig(:id)&.to_s
  end

  def in_reply_to_account_id(status)
    reply_info = find_reply_to_info(status)
    reply_info&.dig(:actor_id)&.to_s
  end

  def find_reply_to_info(status)
    return nil if status.in_reply_to_ap_id.blank?

    # キャッシュされたリプライ先情報があれば使用
    return @reply_to_cache[status.in_reply_to_ap_id] if defined?(@reply_to_cache) && @reply_to_cache

    # フォールバック: 個別クエリ（同一ステータスでの重複クエリを防止）
    @reply_to_fallback_cache ||= {}
    unless @reply_to_fallback_cache.key?(status.in_reply_to_ap_id)
      obj = ActivityPubObject.find_by(ap_id: status.in_reply_to_ap_id)
      @reply_to_fallback_cache[status.in_reply_to_ap_id] = ({ id: obj.id, actor_id: obj.actor_id } if obj)
    end
    @reply_to_fallback_cache[status.in_reply_to_ap_id]
  end

  # バッチプリロード: タイムライン全体のインタラクション状態を一括取得（N+1回避）
  def preload_interaction_data(statuses)
    return unless current_user

    status_ids = statuses.map(&:id)
    @favourited_ids = current_user.favourites.where(object_id: status_ids).pluck(:object_id).to_set
    @reblogged_ids = current_user.reblogs.where(object_id: status_ids).pluck(:object_id).to_set
    @bookmarked_ids = current_user.bookmarks.where(object_id: status_ids).pluck(:object_id).to_set
    @pinned_ids = current_user.pinned_statuses.where(object_id: status_ids).pluck(:object_id).to_set
    @quoted_ids = current_user.quote_posts.where(quoted_object_id: status_ids).pluck(:quoted_object_id).to_set
    @muted_conversation_keys = current_user.conversation_mutes.pluck(:conversation_ap_id).to_set
  end

  def favourited_by_current_user?(status)
    return false unless current_user
    return @favourited_ids.include?(status.id) if defined?(@favourited_ids) && @favourited_ids

    current_user.favourites.exists?(object: status)
  end

  def reblogged_by_current_user?(status)
    return false unless current_user
    return @reblogged_ids.include?(status.id) if defined?(@reblogged_ids) && @reblogged_ids

    current_user.reblogs.exists?(object: status)
  end

  def muted_by_current_user?(status)
    return false unless current_user

    # 投稿の属する会話をミュートしているか(Mastodonの muted と同じ)。作者のミュートは relationship の muting で返す
    return @muted_conversation_keys.include?(status.conversation_key) if defined?(@muted_conversation_keys) && @muted_conversation_keys

    current_user.muting_conversation?(status)
  end

  def bookmarked_by_current_user?(status)
    return false unless current_user
    return @bookmarked_ids.include?(status.id) if defined?(@bookmarked_ids) && @bookmarked_ids

    current_user.bookmarks.exists?(object: status)
  end

  def pinned_by_current_user?(status)
    # AccountsController#statusesの場合は、そのアカウントが固定した投稿かどうかを返す
    return pinned_by_author?(status) if account_statuses_request?

    return false unless current_user
    return @pinned_ids.include?(status.id) if defined?(@pinned_ids) && @pinned_ids

    current_user.pinned_statuses.exists?(object: status)
  end

  def account_statuses_request?
    params[:controller] == 'api/v1/accounts' && params[:action] == 'statuses'
  end

  # 作者がその投稿を固定しているか。一覧では preload_author_pins で読んだものを使う
  def pinned_by_author?(status)
    return @author_pinned_ids.include?(status.id) if defined?(@author_pinned_ids) && @author_pinned_ids

    PinnedStatus.exists?(actor_id: status.actor_id, object_id: status.id)
  end

  # 一覧の投稿のうち、作者が固定しているものを1回の問い合わせで読む
  def preload_author_pins(statuses)
    pins = PinnedStatus.where(object_id: statuses.map(&:id)).pluck(:actor_id, :object_id).to_set
    @author_pinned_ids = statuses.select { |status| pins.include?([status.actor_id, status.id]) }.to_set(&:id)
  end

  def quoted_by_current_user?(status)
    return false unless current_user
    return @quoted_ids.include?(status.id) if defined?(@quoted_ids) && @quoted_ids

    current_user.quote_posts.exists?(quoted_object: status)
  end

  # 誰が引用できるか(Mastodon 4.5のQuoteApproval)。クライアントはcurrent_userが
  # automaticかmanualのときだけ引用ボタンを出す
  def quote_approval_data(status)
    policy = QuotePolicy.new(status)
    { automatic: policy.automatic, manual: policy.manual, current_user: policy.for(current_user) }
  end

  # Mastodon 4.5公式のQuoteエンティティ形({state:, quoted_status:})で出力する。引用元は完全なStatusにする。
  # 引用元の中の引用(shallow)はShallowQuote({state:, quoted_status_id:})にして、入れ子を1段で止める(Mastodonと同じ)。
  # 作者のサーバの承認待ちはpending、見る権限のない引用元はunauthorizedで、どちらも中身を出さない
  def build_quote_data(status, shallow: false)
    # キャッシュがあればそれを使用
    quote_post = if defined?(@quote_cache) && @quote_cache
                   @quote_cache[status.id]
                 else
                   status.quote_posts.first
                 end
    quoted_object = quote_post&.quoted_object
    return nil unless quoted_object&.actor

    state = quote_state(quote_post, quoted_object)
    accepted = state == 'accepted'
    if shallow
      { state: state, quoted_status_id: (quoted_object.id.to_s if accepted) }
    else
      { state: state, quoted_status: (serialized_status(quoted_object, shallow_quote: true) if accepted) }
    end
  end

  def quote_state(quote_post, quoted_object)
    return 'pending' if quote_post.awaiting_approval?
    return 'unauthorized' unless quoted_object.visible_to?(current_user)

    'accepted'
  end

  # 投稿が引用を含むか。タイムラインではpreload_quote_dataで読んだものを使う
  def quoting?(status)
    return @quote_cache.key?(status.id) if defined?(@quote_cache) && @quote_cache

    status.quote_posts.exists?
  end

  # 引用された数。タイムラインではpreload_quote_dataの一括カウントを使いN+1を避ける
  def quotes_count_for(status)
    return @quotes_count_cache[status.id] || 0 if defined?(@quotes_count_cache) && @quotes_count_cache

    status.quotes_of_this.count
  end

  # 締め切った後の票数をまだ取得していない他サーバの投票は、投稿を表示したときにも取り直す(ジョブで行い、
  # この応答は待たない)。締め切る前の投票は、投票のAPI(GET /api/v1/polls/:id)で表示したときだけ取り直す
  def serialize_poll(status)
    poll = status.poll
    poll.refresh_later(current_user) if current_user && poll&.expired?
    serialize_poll_with_actor(poll, current_user)
  end

  # 引用を含む投稿にはカードを付けない(Mastodonの FetchLinkCardService と同じ。引用とカードが並ばない)
  def serialize_preview_card(status)
    return nil if status.content.blank?
    return nil if quoting?(status)

    # キャッシュがあればそれを使用
    if defined?(@link_preview_cache) && @link_preview_cache
      link_preview = @link_preview_cache[status.id]
    else
      urls = extract_urls_from_content(status.content)
      return nil if urls.empty?

      preview_url = urls.first
      link_preview = LinkPreview.find_by(url: preview_url)
      LinkPreview.mark_used(link_preview)
    end
    return nil if link_preview&.title.blank?

    {
      url: link_preview.url,
      title: link_preview.title || '',
      description: link_preview.description || '',
      # カードはOGPから作るので、種類はいつも link(Mastodonの PreviewCard.type は link・photo・video・rich のどれかで、
      # OGPから作ったカードは link)。保存した preview_type は og:type の値(website・article など)なので使わない
      type: 'link',
      author_name: link_preview.author_name || '',
      author_url: link_preview.author_url || '',
      provider_name: link_preview.site_name || '',
      provider_url: '',
      html: '',
      width: 0,
      height: 0,
      image: link_preview.image,
      embed_url: '',
      blurhash: nil,
      authors: preview_card_authors(link_preview)
    }.merge(missing_attribution(link_preview))
  end

  # カードの作者(Mastodonの PreviewCard#authors と同じ形)。名前・URL・アカウントのどれかがあれば1人、無ければ空。
  # 名前とURLは無くても空文字にする(Moshidonは name が null のカードを読めない)。アカウントは、ページの
  # fediverse:creator が名乗り、そのアカウントがページのドメインを載せているときだけ出す
  def preview_card_authors(link_preview)
    actor = link_preview.author_actor if link_preview.author_actor_id
    return [] if link_preview.author_name.blank? && link_preview.author_url.blank? && actor.nil?

    [{ name: link_preview.author_name || '', url: link_preview.author_url || '', account: actor && serialized_account(actor) }]
  end

  # 作者を名乗られたのに、ページのドメインを載せていないのが見ている本人のときだけ true。
  # ログインしていなければ出さない(Mastodonの REST::PreviewCardSerializer と同じ)
  def missing_attribution(link_preview)
    return {} unless current_user

    { missing_attribution: link_preview.unverified_author_actor_id.present? && link_preview.unverified_author_actor_id == current_user.id }
  end

  # リプライ先情報をバルクで取得してキャッシュ
  def preload_reply_to_data(statuses)
    # リプライ先AP IDを収集
    reply_to_ap_ids = statuses.filter_map(&:in_reply_to_ap_id).uniq
    return unless reply_to_ap_ids.any?

    # 一度のクエリでリプライ先の情報を取得（actor_idはカラムなのでincludesは不要）
    reply_objects = ActivityPubObject.where(ap_id: reply_to_ap_ids)
                                     .select(:id, :ap_id, :actor_id)
                                     .index_by(&:ap_id)

    # キャッシュ用のハッシュを構築
    @reply_to_cache = reply_objects.transform_values do |obj|
      {
        id: obj.id,
        actor_id: obj.actor_id
      }
    end
  end

  # quote_posts情報をバルクで取得してキャッシュ。引用元の投稿の引用(入れ子)も、状態を出すために読む。
  # 引用元の投稿も完全なStatusとして出すので、一覧の投稿と同じ関連を読む
  def preload_quote_data(statuses)
    status_ids = statuses.map(&:id)
    quote_posts = QuotePost.where(object_id: status_ids).includes(:actor, quoted_object: ActivityPubObject::STATUS_INCLUDES).to_a
    quoted_ids = quote_posts.map(&:quoted_object_id).uniq - status_ids
    # 入れ子の引用は状態と引用元のidだけを出すので、承認待ちかを決める作者まで読めばよい
    nested_quote_posts = quoted_ids.empty? ? [] : QuotePost.where(object_id: quoted_ids).includes(:actor, quoted_object: :actor).to_a

    @quote_cache = {}
    (quote_posts + nested_quote_posts).each do |qp|
      @quote_cache[qp[:object_id]] ||= qp
    end

    # quotes_count用の一括カウント(被引用数)。引用元の投稿の分も数える
    @quotes_count_cache = QuotePost.where(quoted_object_id: status_ids + quoted_ids).group(:quoted_object_id).count
  end

  # preload_quote_dataで読んだ、statusesの引用元の投稿
  def preloaded_quoted_statuses(statuses)
    statuses.filter_map { |status| @quote_cache[status.id]&.quoted_object }
  end

  # link_preview情報をバルクで取得してキャッシュ。先頭のURLが同じ投稿が複数あっても、どれにもカードを付ける
  def preload_link_previews(statuses)
    first_urls = statuses.each_with_object({}) do |status, urls|
      next if status.content.blank?

      url = extract_urls_from_content(status.content).first
      urls[status.id] = url if url
    end

    return if first_urls.empty?

    previews = LinkPreview.where(url: first_urls.values.uniq)
                          .includes(author_actor: { avatar_attachment: :blob, header_attachment: :blob }).index_by(&:url)
    LinkPreview.mark_used(previews.values)
    @link_preview_cache = first_urls.transform_values { |url| previews[url] }.compact
  end

  # mentionsをキャッシュ用ハッシュに整理（base queryで既にプリロード済みのデータを使用）
  def preload_mentions_data(statuses)
    @mentions_cache = {}
    statuses.each do |status|
      next unless status.respond_to?(:mentions)

      # base_timeline_queryのincludesで既にロード済みのmentionsを使用（追加クエリなし）
      status.mentions.each do |mention|
        (@mentions_cache[mention[:object_id]] ||= []) << mention
      end
    end
  end

  # 絵文字をバルクでプリロード
  def preload_emojis_data(statuses)
    all_shortcodes = Set.new
    domain_shortcodes = Hash.new { |h, k| h[k] = Set.new }

    statuses.each do |status|
      # CW(summary)内の絵文字も抽出対象(本文と同様にemojis配列へ載せる)
      text = [status.content, status.summary].compact_blank.join(' ')
      next if text.blank?

      shortcodes = EmojiPresenter.extract_shortcodes_from(text)
      # ドメイン修飾形(:name@host:)は指定ドメインの絵文字として先読みする
      qualified, shortcodes = shortcodes.partition { |c| c.include?('@') }
      qualified.each do |token|
        name, host = EmojiPresenter.split_qualified(token)
        domain_shortcodes[host] << name if host
      end
      all_shortcodes.merge(shortcodes)
      domain = status.actor&.domain
      domain_shortcodes[domain].merge(shortcodes) if domain.present?
    end

    return if all_shortcodes.empty? && domain_shortcodes.empty?

    # 一括クエリでカスタム絵文字を取得（画像添付=ローカルキャッシュのURL生成でN+1にならないよう先読み）
    local_emojis = CustomEmoji.enabled.visible.includes(image_attachment: :blob)
                              .where(shortcode: all_shortcodes.to_a, domain: nil).index_by(&:shortcode)

    # リモート絵文字を一括クエリで取得（ドメインごとの個別クエリを回避）
    remote_emojis = {}
    all_remote_domains = domain_shortcodes.keys
    all_remote_codes = domain_shortcodes.values.flat_map(&:to_a).uniq
    if all_remote_codes.any?
      CustomEmoji.enabled.remote.includes(image_attachment: :blob)
                 .where(shortcode: all_remote_codes, domain: all_remote_domains)
                 .find_each do |emoji|
                   remote_emojis["#{emoji.shortcode}:#{emoji.domain}"] = emoji
      end

      # フォールバック用：まだ見つかっていないショートコードをドメイン無指定で検索
      found_shortcodes = remote_emojis.values.to_set(&:shortcode)
      remaining = all_shortcodes - local_emojis.keys - found_shortcodes
      if remaining.any?
        # 同名絵文字の全ドメイン分を読まず、shortcodeごとに1件だけ読む
        fallback_ids = CustomEmoji.enabled.remote.where(shortcode: remaining.to_a).group(:shortcode).minimum(:id).values
        CustomEmoji.includes(image_attachment: :blob).where(id: fallback_ids).find_each do |emoji|
          remote_emojis["#{emoji.shortcode}:"] ||= emoji
        end
      end
    end

    @emoji_cache = { local: local_emojis, remote: remote_emojis }
  end

  # アカウント絵文字をバルクでプリロード
  def preload_account_emojis(actors)
    all_shortcodes = Set.new

    actors.each do |actor|
      text = [actor.display_name, actor.note].compact.join(' ')
      if actor.fields.present?
        begin
          fields = JSON.parse(actor.fields)
          text = "#{text} #{fields.map { |f| [f['name'], f['value']].compact.join(' ') }.join(' ')}"
        rescue JSON::ParserError
          # ignore
        end
      end
      all_shortcodes.merge(EmojiPresenter.extract_shortcodes_from(text))
    end

    return if all_shortcodes.empty?

    codes = all_shortcodes.to_a
    domains = actors.filter_map(&:domain).uniq
    # 画像(R2キャッシュ)の添付も先読みし、絵文字ごとに添付・blobを引かない
    local = CustomEmoji.enabled.visible.includes(image_attachment: :blob)
                       .where(shortcode: codes, domain: nil).index_by(&:shortcode)
    # 同名絵文字は多数のサーバにあるため、全ドメイン分ではなくアカウントのドメインの版を読み、
    # どこにも無いshortcodeだけ他ドメインの1件で補う(AccountSerializer#account_emojisの選択順に対応)
    remote = if domains.any?
               CustomEmoji.enabled.remote.includes(image_attachment: :blob)
                          .where(shortcode: codes, domain: domains).group_by(&:shortcode)
             else
               {}
             end
    missing = codes - remote.keys - local.keys
    if missing.any?
      fallback_ids = CustomEmoji.enabled.remote.where(shortcode: missing).group(:shortcode).minimum(:id).values
      CustomEmoji.includes(image_attachment: :blob).where(id: fallback_ids).find_each do |emoji|
        (remote[emoji.shortcode] ||= []) << emoji
      end
    end

    if defined?(@account_emoji_cache) && @account_emoji_cache
      @account_emoji_cache[:local].merge!(local)
      # 同じshortcodeの候補は足し合わせる(先に先読みしたアカウントのドメインの版を残す)
      @account_emoji_cache[:remote].merge!(remote) { |_shortcode, known, found| (known + found).uniq(&:id) }
    else
      @account_emoji_cache = { local: local, remote: remote }
    end
  end

  # ステータス表示に必要な全データを一括プリロード（N+1回避）。引用元の投稿も完全なStatusとして出すので、
  # 引用元とその作者も同じ先読みに含める。絵文字などの先読みはキャッシュを作り直すので、それぞれ1回だけ呼ぶ
  def preload_all_status_data(statuses)
    return if statuses.blank?

    preload_quote_data(statuses)
    all_statuses = (statuses.to_a + preloaded_quoted_statuses(statuses)).uniq(&:id)
    preload_reply_to_data(all_statuses)
    preload_interaction_data(all_statuses)
    preload_author_pins(all_statuses) if account_statuses_request?
    preload_link_previews(all_statuses)
    preload_mentions_data(all_statuses)
    preload_emojis_data(all_statuses)
    # カードの作者のアカウントも、投稿の作者と同じく絵文字・最終投稿日を先読みする
    actors = (all_statuses.filter_map(&:actor) + preloaded_card_authors).uniq(&:id)
    preload_last_status_at(actors.map(&:id))
    preload_account_emojis(actors)
    reuse_serialized_accounts
  end

  # preload_link_previews で読んだカードの作者のアカウント
  def preloaded_card_authors
    return [] unless @link_preview_cache

    @link_preview_cache.values.filter_map(&:author_actor)
  end

  # 投稿の外に出すアカウント(ブーストした人・通知の送り主など)の絵文字と最終投稿日を先読みする
  def preload_account_data(actors)
    return if actors.blank?

    preload_account_emojis(actors)
    preload_last_status_at(actors.map(&:id))
    reuse_serialized_accounts
  end

  # 先読みしたものを捨てる。前の先読みが残っていると、それに無い投稿やアカウントの絵文字などを引かずに欠かす
  def clear_preloaded_status_data
    PRELOADED_STATUS_DATA.each { |name| instance_variable_set(name, nil) }
  end

  # moshidon互換性のためのヘルパーメソッド
  def ensure_array(value)
    return [] if value.nil?
    return value if value.is_a?(Array)

    [value] # 単一の値を配列に変換
  end

  # APIで返す本文。最初に許可リストで無害化し(絵文字の<img>はショートコードに戻る)、
  # メンション・ハッシュタグ・URLのリンク付けは、無害化した木のテキストの部分にだけ行う
  def parse_content_for_api_with_mentions(status)
    return '' if status.content.blank?

    fragment = StrictHtmlSanitizer.fragment(status.content)

    # リモートサーバからの複雑なメンション構造を正規化
    rewrite_mention_cards(fragment)
    # Mastodon形式の分割URLリンクを修正（防御的処理）
    rewrite_split_url_links(fragment)
    # URLを先にリンクにする。URLの中の @user@host や #tag が、メンションやハッシュタグのリンクで分断されない
    link_api_urls(fragment)
    # 既存のmentionレコードとstatus.tagsのDB情報を使って、メンションとハッシュタグをリンクにする
    replace_text_outside_links(fragment, mention_replacements(fragment, mention_records_for(status)).merge(hashtag_replacements(status)))

    fragment.to_html
  rescue ArgumentError
    # 解析できないHTMLは文字として返す
    StrictHtmlSanitizer.sanitize(status.content)
  end

  def mention_records_for(status)
    if defined?(@mentions_cache) && @mentions_cache
      @mentions_cache[status.id] || []
    else
      status.mentions.includes(:actor).to_a
    end
  end

  # URLリンク化（既存のaタグは保持）
  def link_api_urls(fragment)
    rewrite_linkable_text(fragment) do |text|
      split_link_segments([text], URL_PATTERN) do |match|
        url = ERB::Util.html_escape(match[0])
        # www.で始まる場合はhttps://を補完
        href = url.start_with?('www.') ? "https://#{url}" : url
        %(<a href="#{href}" #{API_LINK_ATTRIBUTES}>#{mask_protocol(href)}</a>)
      end
    end
  end

  # まだリンクになっていないメンションの「本文中の文字列 => リンク」
  def mention_replacements(fragment, mentions)
    return {} if mentions.empty?

    links = fragment.css('a')
    linked_hrefs = links.filter_map { |link| link['href'] }.to_set
    linked_texts = links.to_set { |link| link.text.strip }

    mentions.each_with_object({}) do |mention, replacements|
      actor = mention.actor
      # リンク先にできるのはhttp(s)のap_idだけ
      next unless actor&.ap_id.to_s.match?(/\Ahttps?:\/\//i)
      # 既にリンクになっているメンション（正規化後のh-card形式も含む）
      next if linked_hrefs.include?(actor.ap_id) || linked_texts.include?("@#{actor.username}")
      next if actor.domain && linked_hrefs.include?("https://#{actor.domain}/users/#{actor.username}")

      # ローカルユーザにはドメイン部分なし
      mention_text = actor.local? ? "@#{actor.username}" : "@#{actor.username}@#{actor.domain}"
      # Mastodon標準のh-card形式でメンションを作成
      replacements[mention_text] ||= %(<a href="#{CGI.escapeHTML(actor.ap_id.to_s)}" class="h-card mention" #{API_LINK_ATTRIBUTES}>) +
                                     %(<span class="p-nickname">@#{CGI.escapeHTML(actor.username.to_s)}</span></a>)
    end
  end

  # status.tagsの「本文中の文字列 => リンク」
  def hashtag_replacements(status)
    return {} unless status.respond_to?(:tags) && status.tags.any?

    base_url = Rails.application.config.activitypub.base_url

    status.tags.each_with_object({}) do |tag, replacements|
      display_name = tag.display_name.presence || tag.name
      tag_url = "#{base_url}/tags/#{ERB::Util.url_encode(tag.name)}"
      link = %(<a href="#{tag_url}" class="mention hashtag" #{API_TAG_LINK_ATTRIBUTES}>) +
             %(#<span>#{CGI.escapeHTML(display_name)}</span></a>)

      # display_name（大文字小文字を区別）と、それと異なる場合は正規化名でも探す
      replacements["##{display_name}"] ||= link
      replacements["##{tag.name}"] ||= link if tag.name != display_name.downcase
    end
  end

  def default_status_structure
    # エラー時のフォールバック構造
    {
      id: '0',
      created_at: Time.current.iso8601,
      edited_at: nil,
      uri: '',
      url: '',
      visibility: 'public',
      language: nil,
      sensitive: false,
      in_reply_to_id: nil,
      in_reply_to_account_id: nil,
      replies_count: 0,
      reblogs_count: 0,
      favourites_count: 0,
      favourited: false,
      reblogged: false,
      bookmarked: false,
      pinned: false,
      quotes_count: 0,
      quoted: false,
      spoiler_text: '',
      content: '',
      account: {},
      reblog: nil,
      quote: nil,
      media_attachments: [],
      mentions: [],
      tags: [],
      emojis: [],
      card: nil,
      poll: nil
    }
  end
end
