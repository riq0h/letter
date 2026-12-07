# frozen_string_literal: true

require_relative 'concerns/actor_attachment_processing'
require_relative 'concerns/emoji_tag_processing'

# 他サーバのアカウントの文書(ActivityPubのアクター)から、Actorの記録を登録・更新する
# (MastodonのActivityPub::ProcessAccountServiceに当たる)。
# 署名の確認・取得・WebFinger・プロフィールの更新(Update)のどこから来た文書でも、
# 保存する項目・鍵の読み方・必須の項目をここでそろえる。
# 文書が本当にそのid のサーバから来たものかは、呼び出す側で確かめておく
class RemoteActorRecorder
  include ActorAttachmentProcessing
  include EmojiTagProcessing
  include ActorIdentityResolver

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

  # 文書から公開鍵のPEMを読む。publicKey.publicKeyPem を優先し、無ければ FEP-521a の
  # assertionMethod(Multikey)から復元する。読めなければnil
  def self.public_key_pem(actor_data)
    new(actor_data).public_key_pem
  end

  # 登録する。登録できない文書なら Error。同じアカウントがもうあれば、そのActorを返す
  # uri: 登録するid。取得したURLと文書のidが(同じサーバの中で)異なるときに、取得したURLを渡す
  # images: アバター・ヘッダーを取り込むジョブを積むか
  def self.create!(actor_data, uri: nil, images: false)
    new(actor_data, uri: uri).create!(images: images)
  end

  # 既存のActorを文書の内容に更新する。反映できない文書なら Error
  def self.update!(actor, actor_data, images: true)
    new(actor_data, uri: actor.ap_id).update!(actor, images: images)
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

  def initialize(actor_data, uri: nil)
    @data = actor_data.is_a?(Hash) ? actor_data : {}
    @uri = uri || @data['id']
  end

  def create!(images: false)
    check_document!
    raise Error, "Actor #{@uri} has no public key" if public_key_pem.blank?

    attrs = identity_attributes.merge(profile_attributes)
    actor = Actor.create!(attrs)
    after_save(actor, images: images, pins: true)
    actor
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    resolved = resolve_actor_identity_conflict(@uri, attrs[:username], attrs[:domain], attrs)
    return resolved if resolved

    raise Error, "Actor #{@uri} could not be saved: #{e.message}"
  end

  def update!(actor, images: true)
    return actor if actor.local?

    check_document!
    featured_url_before = actor.featured_url
    # 同一性の根幹(ap_id・username・domain)は変えない。鍵は、文書から読めたときだけ入れ替える
    attrs = profile_attributes
    attrs = attrs.except(:public_key) if attrs[:public_key].blank?
    actor.update!(attrs)
    after_save(actor, images: images, pins: actor.featured_url != featured_url_before)
    actor
  rescue ActiveRecord::RecordInvalid => e
    raise Error, "Actor #{@uri} could not be updated: #{e.message}"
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
    return unless document_username.to_s.length > MAX_USERNAME_LENGTH

    raise Error, "Actor #{@uri} has a username longer than #{MAX_USERNAME_LENGTH} characters"
  end

  def identity_attributes
    {
      ap_id: @uri,
      username: document_username,
      domain: URI.parse(@uri).host,
      local: false
    }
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
      **image_descriptions
    }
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

  # 保存した後の処理。絵文字の取り込み、アバター・ヘッダーの取り込み(ジョブ)、ピン留めの取得(ジョブ)
  def after_save(actor, images:, pins:)
    process_emoji_tags(@data['tag'], domain: actor.domain)
    AttachRemoteActorImagesJob.perform_later(actor.id) if images
    UpdatePinPostsJob.perform_later(actor.id) if pins && actor.featured_url.present?
    # 投稿数・フォロー数・フォロワー数は、相手のコレクションからジョブで読む
    RemoteActorCountsFetcher.sync_later(actor)
  end
end
