# frozen_string_literal: true

require 'stringio'

# リモートアクターの作成を担当するサービス
class ActorCreationService
  include SsrfProtection

  # アバター・ヘッダーとして取り込む画像の大きさの上限(Mastodonの8MBの2倍)
  MAX_IMAGE_SIZE = 16.megabytes
  # 添付の名前と、アカウントの文書でそのURLを持つ項目
  IMAGE_FIELDS = { avatar: 'icon', header: 'image' }.freeze

  def self.create_from_activitypub_data(actor_data)
    new.create_from_activitypub_data(actor_data)
  end

  # 保存する項目は、ほかの経路と同じ(RemoteActorRecorder)。アバターとヘッダー画像は、ジョブで取り込んで添付する
  def create_from_activitypub_data(actor_data)
    RemoteActorRecorder.create!(actor_data, images: true)
  rescue RemoteActorRecorder::Error => e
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
      if image_url
        attach_remote_image(actor, attachment_name, image_url)
      elsif actor_data[field_name].blank?
        remove_remote_image(actor, attachment_name)
      end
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

  # 文書から画像が消えていたら、取り込んであった画像も外す(Mastodonと同じ)
  def remove_remote_image(actor, attachment_name)
    attachment = actor.public_send(attachment_name)
    attachment.purge if attachment.attached?
  rescue StandardError => e
    Rails.logger.warn "Failed to remove #{attachment_name} for actor #{actor.ap_id}: #{e.message}"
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
  # 取れなかったときはnil。大きさが上限を超えると OutboundHttp::BodyTooLargeError(時間では打ち切らない)
  def download_image(image_url)
    response = ssrf_safe_get(image_url, headers: { 'User-Agent' => InstanceConfig.user_agent(:web) },
                                        open_timeout: 5, timeout: 10, max_body_size: MAX_IMAGE_SIZE)
    return nil unless response&.success?

    [response.body, response.headers['content-type']]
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
