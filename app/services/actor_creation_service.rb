# frozen_string_literal: true

require 'net/http'
require 'stringio'

# リモートアクターの作成を担当するサービス
class ActorCreationService
  include ActorAttachmentProcessing
  include ActorIdentityResolver
  include SsrfProtection

  def self.create_from_activitypub_data(actor_data)
    new.create_from_activitypub_data(actor_data)
  end

  def create_from_activitypub_data(actor_data)
    attrs = build_actor_attributes(actor_data)
    actor = Actor.create!(attrs)

    # アバターとヘッダー画像を非同期で添付
    attach_remote_images(actor, actor_data)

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

  private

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

  def attach_remote_images(actor, actor_data)
    # アバター画像を添付 (Bluesky Bridge対応)
    if (avatar_url = extract_image_url(actor_data, 'icon'))
      attach_remote_image(actor, :avatar, avatar_url)
    end

    # ヘッダー画像を添付 (Bluesky Bridge対応)
    if (header_url = extract_image_url(actor_data, 'image'))
      attach_remote_image(actor, :header, header_url)
    end
  rescue StandardError => e
    Rails.logger.warn "Failed to attach images for actor #{actor.ap_id}: #{e.message}"
  end

  def attach_remote_image(actor, attachment_name, image_url)
    return if image_url.blank?
    # 取得元URLが前回添付時と同じなら再取得しない。毎回再添付するとblobキー(=配信URL)が
    # 変わって旧URLがpurgeされ、クライアントがキャッシュ済みの旧URLが404になり
    # 「アバターが欠落→リロードで直る」現象を生むため(URL不変=画像不変とみなす)
    return if same_source_already_attached?(actor, attachment_name, image_url)

    response = fetch_image_response(image_url)
    return unless response

    content_type, filename = extract_image_metadata(response, image_url)
    attach_image_to_actor(actor, attachment_name, response.body,
                          filename: filename, content_type: content_type, source_url: image_url)
  rescue StandardError => e
    Rails.logger.warn "Failed to attach #{attachment_name} for actor #{actor.ap_id}: #{e.message}"
  end

  def same_source_already_attached?(actor, attachment_name, image_url)
    attachment = actor.public_send(attachment_name)
    attachment.attached? && attachment.blob.metadata['source_url'] == image_url
  end

  def fetch_image_response(image_url, redirect_limit: 3)
    return nil unless validate_url_for_ssrf!(image_url)
    return nil if redirect_limit <= 0

    uri = URI(image_url)
    # タイムアウトとUser-Agentを明示。素のNet::HTTP.get_responseはUA無し(UAで弾くCDNから403)・
    # タイムアウト無し(遅いリモートがinbox処理を長時間ブロック)だったため。
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                                   open_timeout: 5, read_timeout: 10) do |http|
      request = Net::HTTP::Get.new(uri)
      request['User-Agent'] = InstanceConfig.user_agent(:web)
      http.request(request)
    end

    case response
    when Net::HTTPSuccess
      response
    when Net::HTTPRedirection
      redirect_url = response['location']
      return nil if redirect_url.blank?

      # 相対URLの場合は元のURIから解決
      redirect_url = URI.join(uri, redirect_url).to_s
      fetch_image_response(redirect_url, redirect_limit: redirect_limit - 1)
    end
  end

  def extract_image_metadata(response, image_url)
    content_type = response['content-type'] || 'application/octet-stream'
    filename = File.basename(URI(image_url).path).presence || 'image'
    filename = add_extension_if_needed(filename, content_type)
    [content_type, filename]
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
