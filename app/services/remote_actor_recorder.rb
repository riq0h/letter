# frozen_string_literal: true

require_relative 'concerns/actor_attachment_processing'
require_relative 'concerns/emoji_tag_processing'

# 他サーバのアカウントの文書(ActivityPubのアクター)から、Actorの記録を登録・更新する
# (MastodonのActivityPub::ProcessAccountServiceに当たる)。
# 署名の確認・取得・WebFinger・プロフィールの更新(Update)のどこから来た文書でも、
# 保存する項目・鍵の読み方・必須の項目をここでそろえる。
# 文書が本当にそのid のサーバから来たものかは、呼び出す側で確かめておく。
# アカウントを見分けるのは id(ap_id)。同じハンドルを名乗る別の id の文書は、WebFingerでそのハンドルが
# 新しい id を指すと確かめられたときだけ、そのハンドルを持つアカウントの記録を新しい id に付け替える
# (相手のサーバがデータを失った・実装を替えたときに、フォローなどの関係を保つ。MastodonのProcessAccountServiceと同じ)。
# 確かめられなければ、付け替えも登録もしない。ハンドルの決め方は RemoteActorHandle
class RemoteActorRecorder
  include ActorAttachmentProcessing
  include EmojiTagProcessing

  class Error < StandardError; end

  # ユーザ名の長さの上限。超えるアカウントは登録も更新もしない。
  # Mastodonは2,048字(Account::USERNAME_LENGTH_HARD_LIMIT)。その2倍
  MAX_USERNAME_LENGTH = 4_096

  # Actorの検証と同じ長さの上限。長すぎる値で更新全体を落とさないよう、切り詰めて保存する
  # (MastodonもDISPLAY_NAME_LENGTH_HARD_LIMIT・NOTE_LENGTH_HARD_LIMITで切り詰める)
  MAX_DISPLAY_NAME_LENGTH = 500
  MAX_NOTE_LENGTH = 10_000
  # プロフィール欄の数の上限。超えた分は捨てる。Mastodonは50(ActivityPub::ProcessAccountService::MAX_PROFILE_FIELDS)。その2倍
  MAX_PROFILE_FIELDS = 100
  # 他サーバのアバター・ヘッダーの説明の長さの上限(自分の説明は Actor::MAX_IMAGE_DESCRIPTION_LENGTH)。Mastodonは10,000字(MediaAttachment::MAX_DESCRIPTION_HARD_LENGTH_LIMIT)。その2倍
  MAX_REMOTE_IMAGE_DESCRIPTION_LENGTH = 20_000
  # 他サーバのアカウントを記事の作者として載せてよいサイトのドメイン(attributionDomains)を読む数の上限。
  # 超えた分は捨てる。Mastodonは256(Account::ATTRIBUTION_DOMAINS_HARD_LIMIT)。その2倍
  MAX_ATTRIBUTION_DOMAINS = 512
  # ハンドルを確かめるために、同じアカウントの文書を取り直すジョブを積む間隔。ハンドルの違う更新が続けて届いても、
  # 同じハンドルを2つのアカウントが交互に名乗っても、取り直しを繰り返さない
  HANDLE_CHECK_INTERVAL = 1.hour
  # 文書の movedTo(引っ越し先)を確かめるジョブを、同じ引っ越し先について積む間隔。確かめられなかった
  # 引っ越し先を名乗る更新が続けて届いても、取り直しを繰り返さない
  MOVED_TO_CHECK_INTERVAL = 1.hour
  # 文書が見せるプロフィールのタブの設定(Mastodon 4.6 以降が出す)。文書に無い項目は今の値のまま(Mastodonと同じ)
  PROFILE_TAB_KEYS = { 'showMedia' => :show_media, 'showRepliesInMedia' => :show_media_replies,
                       'showFeatured' => :show_featured }.freeze
  BOOLEAN_VALUES = [true, false].freeze

  # 文書から公開鍵のPEMを読む。publicKey.publicKeyPem を優先し、無ければ FEP-521a の
  # assertionMethod(Multikey)から復元する。読めなければnil
  def self.public_key_pem(actor_data)
    new(actor_data).public_key_pem
  end

  # 登録する。登録できない文書なら Error。同じ id のアカウントがもうあれば、そのActorを返す。
  # 名乗るハンドルを別の id のアカウントが持っていて、WebFingerでそのハンドルがこの id を指すと確かめられたら、
  # 新しい行は作らず、そのアカウントを新しい id に付け替えて返す
  # uri: 登録するid。取得したURLと文書のidが(同じサーバの中で)異なるときに、取得したURLを渡す
  # images: アバター・ヘッダーを取り込むジョブを積むか
  def self.create!(actor_data, uri: nil, images: false)
    new(actor_data, uri: uri).create!(images: images)
  end

  # 既存のActorを文書の内容に更新する。反映できない文書なら Error。
  # 文書が今と違うハンドルを名乗っていて、WebFingerで確かめられたら、名前も変える。
  # handle_check: :later のときは、ここではWebFingerを引かず、文書を取り直すジョブに確かめと改名を任せる
  # (受信の処理の中では、相手のサーバへ問い合わせない)
  def self.update!(actor, actor_data, images: true, handle_check: :now)
    new(actor_data, uri: actor.ap_id).update!(actor, images: images, handle_check: handle_check)
  end

  # 文書を取った経路(検索・メンションの解決)で、既に知っているアカウントだったとき。
  # 文書が今と違うハンドルを名乗っていれば、WebFingerで確かめて改名する(MastodonのResolveAccountServiceが
  # ProcessAccountServiceを通すのと同じ)。名乗るハンドルが今と同じなら、何もしない(WebFingerも引かない)。
  # 反映できない文書なら、今のままのActorを返す
  def self.renamed(actor, actor_data)
    return actor if actor.local?

    recorder = new(actor_data, uri: actor.ap_id)
    return actor unless recorder.names_another_handle?(actor)

    recorder.update!(actor)
  rescue Error => e
    Rails.logger.warn "Could not check the handle of actor #{actor.ap_id}: #{e.message}"
    actor
  end

  # アバター・ヘッダーの説明をどちらも持たない他サーバのアカウントについて、保存済みの文書(raw_data)から
  # 説明を読んで保存する(rake actors:backfill_image_descriptions から呼ぶ。自動では動かさない)。
  # 説明の見つかったアカウントの数を返す。dry_run なら数えるだけで保存しない
  def self.backfill_image_descriptions(dry_run: false)
    found = 0
    Actor.remote.where(avatar_description: '', header_description: '').select(:id, :raw_data).find_each do |actor|
      descriptions = new(parse_document(actor.raw_data)).image_descriptions
      next if descriptions.values.all?(&:blank?)

      found += 1
      Actor.where(id: actor.id).update_all(descriptions) unless dry_run
    end
    found
  end

  def self.parse_document(raw_data)
    JSON.parse(raw_data.to_s)
  rescue JSON::ParserError
    nil
  end

  # 保存してある文書の movedTo(引っ越し先の URI)。無ければ nil
  def self.moved_to_uri(actor)
    document = parse_document(actor.raw_data)
    ActivityPubOrigin.value_or_id(document['movedTo']).presence if document.is_a?(Hash)
  end

  def initialize(actor_data, uri: nil)
    @data = actor_data.is_a?(Hash) ? actor_data : {}
    @uri = uri || @data['id']
  end

  def create!(images: false)
    check_document!
    raise Error, "Actor #{@uri} has no public key" if public_key_pem.blank?

    registered = Actor.find_by(ap_id: @uri)
    return registered if registered

    handle, confirmed = handles.for_new_actor
    holder = handles.holders_of(handle).first if confirmed
    return take_over!(holder, handle) if holder

    attrs = profile_attributes.merge(handle_attributes(handle), ap_id: @uri, local: false)
    actor = save_with_handle(handle, confirmed: confirmed) { Actor.create!(attrs) }
    after_save(actor, images: images, pins: true)
    actor
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    # 同じアカウントについての別のリクエストが、先に登録していたら、そのアカウントを使う
    Actor.find_by(ap_id: @uri) || raise(Error, "Actor #{@uri} could not be saved: #{e.message}")
  end

  def update!(actor, images: true, handle_check: :now)
    return actor if actor.local?

    check_document!
    featured_url_before = actor.featured_url
    # id(ap_id)は変えない。鍵は、文書から読めたときだけ入れ替える
    attrs = profile_attributes
    attrs = attrs.except(:public_key) if attrs[:public_key].blank?
    # 名前(username・domain)は、文書が今と違うハンドルを名乗り、それをWebFingerで確かめられたときだけ変える
    handle = handles.change_for(actor) if handle_check == :now
    if handle
      Rails.logger.info "Actor #{@uri} is renamed from #{actor.acct} to #{handle}" if actor.acct != handle.to_s
      attrs = attrs.merge(handle_attributes(handle))
    end
    save_with_handle(handle, confirmed: handle.present?) { actor.update!(attrs) }
    check_handle_later(actor) if handle_check == :later && handles.changed_for?(actor)
    after_save(actor, images: images, pins: actor.featured_url != featured_url_before)
    actor
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    raise Error, "Actor #{@uri} could not be updated: #{e.message}"
  end

  # 文書が、今と違うハンドルを名乗っているか(WebFingerは引かない)
  def names_another_handle?(actor)
    handles.changed_for?(actor)
  end

  def image_descriptions
    { avatar_description: image_description('icon'), header_description: image_description('image') }
  end

  def public_key_pem
    return @public_key_pem if defined?(@public_key_pem)

    @public_key_pem = legacy_public_key_pem || multikey_public_key_pem
  end

  private

  # アカウントとして扱える文書か(MastodonのProcessAccountService#callの入口の確認と同じ)。
  # outboxは求めない(リレーのアカウントなどは持たない)
  def check_document!
    raise Error, "Actor #{@uri.inspect} has unsupported URI scheme" if ActivityPubOrigin.host_of(@uri).nil?
    raise Error, "Actor #{@uri} is not an account (type #{@data['type'].inspect})" unless ActorFetcher.actor_type?(@data['type'])
    raise Error, "Actor #{@uri} has no inbox" if collection_url(@data['inbox']).nil?

    check_username_length!(document_username)
  end

  def check_username_length!(username)
    return if username.to_s.length <= MAX_USERNAME_LENGTH

    raise Error, "Actor #{@uri} has a username longer than #{MAX_USERNAME_LENGTH} characters"
  end

  def handles
    @handles ||= RemoteActorHandle.new(@data, @uri)
  end

  # server_host は、ハンドルのドメインが id のホストと違うときだけ入れる。
  # WebFingerで確かめたハンドル(文書の webfinger)のユーザ名にも、文書のユーザ名と同じ上限を当てる
  def handle_attributes(handle)
    check_username_length!(handle.username)
    host = ActivityPubOrigin.host_of(@uri)
    { username: handle.username, domain: handle.domain, server_host: (host unless host == handle.domain) }
  end

  # WebFingerでハンドルが新しい id を指すと確かめられたので、そのハンドルを持つアカウントの記録を新しい id に付け替える
  # (MastodonのProcessAccountServiceが @webfinger_verified のときに Account.find_remote で見つけた記録を使うのと同じ)。
  # フォロー・リスト・投稿・通知はそのアカウントに残る。id・inbox・鍵・プロフィールは新しい文書の値にする。
  # 新しい id のサーバはこちらのフォローを知らないので、フォローを申し込み直す(MastodonのRefollowWorkerと同じ)
  def take_over!(holder, handle)
    previous = holder.ap_id
    attrs = profile_attributes.merge(handle_attributes(handle), ap_id: @uri)
    save_with_handle(handle, confirmed: true, keeping: holder) { holder.update!(attrs) }
    Rails.logger.info "Actor #{holder.id} (#{handle}) moves from #{previous} to #{@uri}; WebFinger confirms the handle"
    Follow.local.where(target_actor: holder).find_each(&:request_again!)
    after_save(holder, images: true, pins: true)
    holder
  end

  # 渡されたブロックで保存する。そのハンドルをほかのアカウント(別の id。keeping は除く)が持っていたら、
  # 同じトランザクションの中で先に手放させる。手放させるのは、ハンドルがこのアカウントのものだとWebFingerで
  # 確かめられたときだけ。手放したアカウントの記録(フォロー・投稿・通知)は、そのアカウントに残る。相手のサーバで
  # 名前を変えたのかもしれないので、文書を取り直して今の名前を確かめる
  # (MastodonのProcessAccountService#rename_conflicting_account!と同じ)
  def save_with_handle(handle, confirmed:, keeping: nil)
    holders = confirmed ? handles.holders_of(handle) - [keeping] : []
    return yield if holders.empty?

    saved = Actor.transaction do
      holders.each(&:invalidate_handle!)
      yield
    end
    holders.each do |holder|
      Rails.logger.info "Handle #{handle} now belongs to #{@uri}; #{holder.ap_id} (actor #{holder.id}) no longer holds it"
      check_handle_later(holder, reason: 'handle_lost')
    end
    saved
  end

  # 文書を取り直して、今のハンドルを確かめる(ジョブ)。間隔は理由ごとに数える(違うハンドルを名乗る更新の確かめを
  # 直前にしていても、ハンドルを手放したアカウントの取り直しは積む)
  def check_handle_later(actor, reason: 'handle_check')
    return unless Rails.cache.write("#{reason}:#{actor.id}", true, expires_in: HANDLE_CHECK_INTERVAL, unless_exist: true)

    RefreshRemoteActorJob.perform_later(actor.id)
  end

  # 文書が名乗るユーザ名。preferredUsername が無ければ、idの最後の部分
  def document_username
    @data['preferredUsername'].presence || File.basename(URI.parse(@uri).path)
  end

  # 文書に無い項目は、Mastodonと同じく空・falseとして保存する(消された項目を古いまま残さない)
  def profile_attributes
    @profile_attributes ||= {
      display_name: decode_actor_display_name(@data)&.slice(0, MAX_DISPLAY_NAME_LENGTH),
      note: decode_actor_note(@data)&.slice(0, MAX_NOTE_LENGTH),
      actor_type: ActorFetcher.actor_type_of(@data['type']),
      inbox_url: collection_url(@data['inbox']),
      outbox_url: collection_url(@data['outbox']),
      followers_url: collection_url(@data['followers']),
      following_url: collection_url(@data['following']),
      featured_url: collection_url(@data['featured']),
      public_key: public_key_pem,
      raw_data: @data.to_json,
      fields: extract_fields_from_attachments(@data, limit: MAX_PROFILE_FIELDS).to_json,
      discoverable: @data['discoverable'] == true,
      manually_approves_followers: @data['manuallyApprovesFollowers'] == true,
      # 先に数を切ってから文字列だけを残す(Mastodonと同じ)。形の整え方は Actor(ActorProfileSettings)
      attribution_domains: Array.wrap(@data['attributionDomains']).take(MAX_ATTRIBUTION_DOMAINS).grep(String),
      **image_descriptions,
      **profile_tab_settings
    }
  end

  def profile_tab_settings
    PROFILE_TAB_KEYS.each_with_object({}) do |(key, column), settings|
      settings[column] = @data[key] if BOOLEAN_VALUES.include?(@data[key])
    end
  end

  # icon・image(Image。配列なら先頭)の説明。summary・name の順に空でないものを使い、前後の空白を除いて
  # 上限の長さまでにする。無ければ空文字(MastodonのActivityPub::ProcessAccountService#image_url_and_description と同じ)
  def image_description(key)
    image = @data[key]
    image = image.first if image.is_a?(Array)
    return '' unless image.is_a?(Hash) && Array.wrap(image['type']).include?('Image')

    text = %w[summary name].lazy.map { |name| RemoteObjectConversion.text_or_first_of_map(image, name) }.find(&:present?)
    text.to_s.strip.slice(0, MAX_REMOTE_IMAGE_DESCRIPTION_LENGTH)
  end

  # inboxやコレクションのURL。文字列、{ 'id' => ... }、それらの配列から、http(s)のURLだけを取り出す
  # (Mastodonの valid_collection_uri と同じ)
  def collection_url(value)
    ActivityPubOrigin.http_url(ActivityPubOrigin.value_or_id(value))
  end

  def legacy_public_key_pem
    key = @data['publicKey']
    key = key.find { |item| item.is_a?(Hash) } if key.is_a?(Array)
    pem = key['publicKeyPem'] if key.is_a?(Hash)
    pem.presence if pem.is_a?(String)
  end

  def multikey_public_key_pem
    Array.wrap(@data['assertionMethod']).each do |method|
      next unless method.is_a?(Hash) && method['type'] == 'Multikey'

      key = MultikeyCodec.decode(method['publicKeyMultibase'])
      return key.public_to_pem if key
    end
    nil
  end

  # 保存した後の処理。絵文字の取り込み、アバター・ヘッダーの取り込み(ジョブ)、ピン留めと注目タグの取得(ジョブ)、
  # 引っ越し先の確かめ(ジョブ)
  def after_save(actor, images:, pins:)
    process_emoji_tags(@data['tag'], domain: actor.domain)
    AttachRemoteActorImagesJob.perform_later(actor.id) if images
    UpdatePinPostsJob.perform_later(actor.id) if pins && actor.featured_url.present?
    # 注目タグは、文書を受け取るたびに取り直す(MastodonのProcessAccountServiceと同じ)。ジョブに渡すのは
    # コレクションの URL だけにする(埋め込まれていれば、その id から取る)
    FetchFeaturedTagsJob.enqueue_for(actor, collection_url(@data['featuredTags'])) unless actor.suspended?
    sync_moved_to(actor)
    # 投稿数・フォロー数・フォロワー数は、相手のコレクションからジョブで読む
    RemoteActorCountsFetcher.sync_later(actor)
    # 補足情報のリンクの持ち主は、こちらで確かめる(ジョブ)
    ProfileLinkVerifier.verify_later(actor)
  end

  # 文書に movedTo が無ければ、引っ越し先の記録を消す(Mastodonと同じ)。今の記録と違う引っ越し先を名乗っていれば、
  # 引っ越し先がこのアカウントを別名に挙げているかをジョブで確かめてから記録する(CheckAccountMovedToJob)
  def sync_moved_to(actor)
    uri = ActivityPubOrigin.value_or_id(@data['movedTo']).presence
    return actor.update_column(:moved_to_actor_id, nil) if uri.nil? && actor.moved_to_actor_id
    return if uri.nil? || uri == actor.moved_to_actor&.ap_id

    key = "moved_to_check:#{actor.id}:#{Digest::SHA256.hexdigest(uri)}"
    return unless Rails.cache.write(key, true, expires_in: MOVED_TO_CHECK_INTERVAL, unless_exist: true)

    CheckAccountMovedToJob.perform_later(actor.id, uri)
  end
end
