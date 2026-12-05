# frozen_string_literal: true

require 'net/http'
require 'stringio'

# リモートアクターの作成を担当するサービス
class ActorCreationService
  include ActorAttachmentProcessing
  include ActorIdentityResolver
  include SsrfProtection

  # アバター・ヘッダーとして取り込む画像の大きさの上限(Mastodonの8MBの2倍)
  MAX_IMAGE_SIZE = 16.megabytes
  # 画像の取得で送るリクエストの数(転送を2回まで追う)
  MAX_IMAGE_REQUESTS = 3
  # 添付の名前と、アカウントの文書でそのURLを持つ項目
  IMAGE_FIELDS = { avatar: 'icon', header: 'image' }.freeze

  def self.create_from_activitypub_data(actor_data)
    new.create_from_activitypub_data(actor_data)
  end

  def create_from_activitypub_data(actor_data)
    attrs = build_actor_attributes(actor_data)
    actor = Actor.create!(attrs)

    # アバターとヘッダー画像は、ジョブで取り込んで添付する
    AttachRemoteActorImagesJob.perform_later(actor.id)

    actor
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    ap_id = actor_data['id']
    username = actor_data['preferredUsername']
    domain = URI.parse(ap_id).host
    resolved = resolve_actor_identity_conflict(ap_id, username, domain, attrs)
    return resolved if resolved

    Rails.logger.error "Failed to create remote actor: #{e.message}"
    nil
  end

  # アカウントの今の文書(raw_data)が示すアバター・ヘッダーを取り込んで添付する。
  # 取得元URLが添付済みのものと同じ画像は取り直さない
  def attach_remote_images(actor)
    actor_data = stored_actor_data(actor)
    return unless actor_data

    IMAGE_FIELDS.each do |attachment_name, field_name|
      image_url = extract_image_url(actor_data, field_name)
      attach_remote_image(actor, attachment_name, image_url) if image_url
    end
  rescue StandardError => e
    Rails.logger.warn "Failed to attach images for actor #{actor.ap_id}: #{e.message}"
  end

  private

  def stored_actor_data(actor)
    data = JSON.parse(Actor.where(id: actor.id).pick(:raw_data).to_s)
    data.is_a?(Hash) ? data : nil
  rescue JSON::ParserError
    nil
  end

  def build_actor_attributes(actor_data)
    {
      **basic_actor_attributes(actor_data),
      **activitypub_urls(actor_data),
      **actor_metadata(actor_data)
    }
  end

  def basic_actor_attributes(actor_data)
    {
      username: actor_data['preferredUsername'],
      domain: URI.parse(actor_data['id']).host,
      display_name: decode_actor_display_name(actor_data),
      note: decode_actor_note(actor_data),
      ap_id: actor_data['id'],
      local: false
    }
  end

  def activitypub_urls(actor_data)
    {
      inbox_url: actor_data['inbox'],
      outbox_url: actor_data['outbox'],
      followers_url: actor_data['followers'],
      following_url: actor_data['following'],
      public_key: actor_data.dig('publicKey', 'publicKeyPem')
    }
  end

  def actor_metadata(actor_data)
    {
      actor_type: ActorFetcher.actor_type_of(actor_data['type']) || 'Person',
      discoverable: actor_data['discoverable'],
      manually_approves_followers: actor_data['manuallyApprovesFollowers'],
      raw_data: actor_data.to_json,
      fields: extract_fields_from_attachments(actor_data).to_json
    }
  end

  def attach_remote_image(actor, attachment_name, image_url)
    return if image_url.blank?
    # 取得元URLが前回添付時と同じなら再取得しない。毎回再添付するとblobキー(=配信URL)が
    # 変わって旧URLがpurgeされ、クライアントがキャッシュ済みの旧URLが404になり
    # 「アバターが欠落→リロードで直る」現象を生むため(URL不変=画像不変とみなす)
    return if same_source_already_attached?(actor, attachment_name, image_url)

    body, content_type = download_image(image_url)
    return unless body

    content_type ||= 'application/octet-stream'
    filename = add_extension_if_needed(File.basename(URI(image_url).path).presence || 'image', content_type)
    attach_image_to_actor(actor, attachment_name, body,
                          filename: filename, content_type: content_type, source_url: image_url)
  rescue StandardError => e
    Rails.logger.warn "Failed to attach #{attachment_name} for actor #{actor.ap_id}: #{e.message}"
  end

  def same_source_already_attached?(actor, attachment_name, image_url)
    attachment = actor.public_send(attachment_name)
    attachment.attached? && attachment.blob.metadata['source_url'] == image_url
  end

  # 画像を取りに行き、[本文, Content-Type] を返す。転送は、各段のURLを確かめながら追う。
  # 取れなかったときや、大きさが上限を超えるときはnil
  def download_image(image_url)
    url = image_url
    MAX_IMAGE_REQUESTS.times do
      return nil unless validate_url_for_ssrf!(url)

      result = request_image(url)
      return nil unless result
      return result[:image] if result[:image]

      url = result[:redirect]
    end
    nil
  end

  # 転送や失敗の応答の本文は読まずに接続を閉じる
  def request_image(url)
    uri = URI(url)
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 5, read_timeout: 10) do |http|
      request = Net::HTTP::Get.new(uri)
      request['User-Agent'] = InstanceConfig.user_agent(:web)
      http.request(request) do |response|
        case response
        when Net::HTTPSuccess
          body = read_image_body(response)
          return body && { image: [body, response['content-type']] }
        when Net::HTTPRedirection
          location = response['location']
          return location.present? ? { redirect: URI.join(uri, location).to_s } : nil
        else
          return nil
        end
      end
    end
  end

  # 本文を上限まで読む。Content-Lengthか、読んだ量が上限を超えればnil(時間では打ち切らない)
  def read_image_body(response)
    return nil if response.content_length.to_i > MAX_IMAGE_SIZE

    body = ''.b
    response.read_body do |chunk|
      body << chunk
      return nil if body.bytesize > MAX_IMAGE_SIZE
    end
    body
  end

  def add_extension_if_needed(filename, content_type)
    return filename if filename.include?('.')

    extension = determine_extension(content_type)
    "#{filename}#{extension}"
  end

  def determine_extension(content_type)
    case content_type
    when /jpeg/ then '.jpg'
    when /png/ then '.png'
    when /gif/ then '.gif'
    when /webp/ then '.webp'
    else '.bin'
    end
  end

  def attach_image_to_actor(actor, attachment_name, image_data, **file_info)
    # 型安全性を確保
    unless image_data.is_a?(String)
      Rails.logger.warn "Invalid image_data type for #{attachment_name}: #{image_data.class}"
      return
    end

    if image_data.empty?
      Rails.logger.warn "Empty image_data for #{attachment_name}"
      return
    end

    # ActorImageProcessorを使用してフォルダ構造を適用
    processor = ActorImageProcessor.new(actor)
    io = StringIO.new(image_data)

    case attachment_name.to_s
    when 'avatar'
      processor.attach_avatar_with_folder(io: io, **file_info)
    when 'header'
      processor.attach_header_with_folder(io: io, **file_info)
    end

    Rails.logger.debug { "Successfully attached #{attachment_name} (#{image_data.bytesize} bytes)" }
  rescue StandardError => e
    Rails.logger.warn "Failed to attach #{attachment_name}: #{e.message} (#{e.class})"
  end

  def extract_image_url(actor_data, field_name)
    # Bluesky Bridge対応: icon/imageがArray形式の場合も処理
    field_data = actor_data[field_name]

    case field_data
    when Hash
      # 標準ActivityPub形式: {"type": "Image", "url": "..."}
      field_data['url']
    when Array
      # Bluesky Bridge形式: [{"type": "Image", "url": "..."}]
      field_data.find { |item| item.is_a?(Hash) && item['url'] }&.dig('url')
    end
  rescue StandardError => e
    Rails.logger.warn "Failed to extract #{field_name} URL: #{e.message}"
    nil
  end
end
