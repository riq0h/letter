# frozen_string_literal: true

require 'marcel'

class RemoteEmojiCopyService
  include SsrfProtection

  # 取り込む絵文字の画像の大きさの上限(Mastodonの256KBの2倍)
  MAX_IMAGE_SIZE = 512.kilobytes
  # 取り込む画像の形式。スクリプトを含みえないラスタ画像に限り、SVGは取り込まない
  # (Mastodonは png・gif・webp。Misskey系のサーバの絵文字にある jpeg・avif も受け入れる)
  IMAGE_TYPES = %w[image/png image/apng image/gif image/webp image/jpeg image/avif].freeze

  def initialize
    @copied_emojis = []
    @failed_copies = []
  end

  # リモート絵文字をローカルにコピー
  def copy_emoji(remote_emoji)
    return { success: false, error: 'ローカル絵文字はコピーできません' } if remote_emoji.local?

    # 既存のローカル絵文字と重複チェック
    existing_local = CustomEmoji.local.find_by(shortcode: remote_emoji.shortcode)
    return { success: false, error: "ショートコード ':#{remote_emoji.shortcode}:' は既に使用されています" } if existing_local

    # 画像をダウンロードしてローカル絵文字を作成
    begin
      local_emoji = create_local_copy(remote_emoji)
      @copied_emojis << local_emoji

      { success: true, emoji: local_emoji }
    rescue StandardError => e
      error_message = "コピーに失敗しました: #{e.message}"
      @failed_copies << { emoji: remote_emoji, error: error_message }

      { success: false, error: error_message }
    end
  end

  # 複数のリモート絵文字を一括コピー
  def copy_multiple(remote_emoji_ids)
    results = {
      success_count: 0,
      failed_count: 0,
      copied_emojis: [],
      failed_copies: []
    }

    remote_emojis = CustomEmoji.remote.where(id: remote_emoji_ids)

    remote_emojis.each do |emoji|
      result = copy_emoji(emoji)

      if result[:success]
        results[:success_count] += 1
        results[:copied_emojis] << result[:emoji]
      else
        results[:failed_count] += 1
        results[:failed_copies] << { emoji: emoji, error: result[:error] }
      end
    end

    results
  end

  # コピー時のショートコード競合解決
  def copy_with_rename(remote_emoji, new_shortcode = nil)
    return { success: false, error: 'ローカル絵文字はコピーできません' } if remote_emoji.local?

    # 新しいショートコードが指定されていない場合は自動生成
    shortcode = new_shortcode || generate_unique_shortcode(remote_emoji.shortcode)

    # ショートコードの重複チェック
    return { success: false, error: "ショートコード ':#{shortcode}:' は既に使用されています" } if CustomEmoji.local.exists?(shortcode: shortcode)

    begin
      local_emoji = create_local_copy(remote_emoji, shortcode)
      @copied_emojis << local_emoji

      { success: true, emoji: local_emoji }
    rescue StandardError => e
      error_message = "コピーに失敗しました: #{e.message}"
      @failed_copies << { emoji: remote_emoji, error: error_message }

      { success: false, error: error_message }
    end
  end

  attr_reader :copied_emojis, :failed_copies

  # リモート絵文字の画像を、その絵文字自身にローカルキャッシュ(R2)として添付する。
  # ローカルコピーは作らず直リンクを廃すことで、リモートCDNのホットリンク保護を根本回避する。
  def cache_in_place(remote_emoji)
    return { success: false, error: 'ローカル絵文字です' } if remote_emoji.local?
    return { success: true, emoji: remote_emoji } if remote_emoji.image.attached?

    source_url = remote_emoji[:image_url]
    return { success: false, error: 'image_url が空です' } if source_url.blank?

    image_data = download_image(source_url)
    # 取りに行っている間に画像のURLが変わっていたら、前のURLの画像は添付しない
    # (新しいURLの取り込みは、URLを更新した側が予約している)
    return { success: false, error: '画像のURLが変わりました' } unless remote_emoji.reload[:image_url] == source_url

    # キャッシュはローカルコピー(emoji/)と区別して cache/ フォルダへ
    attach_image_to_emoji(remote_emoji, image_data, source_url, folder: 'cache')
    remote_emoji.save!

    { success: true, emoji: remote_emoji }
  rescue StandardError => e
    Rails.logger.warn "Failed to cache remote emoji :#{remote_emoji.shortcode}:@#{remote_emoji.domain}: #{e.message}"
    { success: false, error: e.message }
  end

  private

  def create_local_copy(remote_emoji, custom_shortcode = nil)
    shortcode = custom_shortcode || remote_emoji.shortcode

    # 画像をダウンロード
    image_data = download_image(remote_emoji.image_url)

    # ローカル絵文字を作成
    local_emoji = CustomEmoji.new(
      shortcode: shortcode,
      domain: nil, # ローカル絵文字
      disabled: false,
      visible_in_picker: true,
      category_id: remote_emoji.category_id
    )

    # 画像を添付
    attach_image_to_emoji(local_emoji, image_data, remote_emoji.image_url)

    # 保存実行
    local_emoji.save!

    local_emoji
  rescue StandardError => e
    Rails.logger.warn "Failed to create local copy of emoji :#{remote_emoji.shortcode}: #{e.class}: #{e.message}"
    raise "Failed to create local copy: #{e.message}"
  end

  # 画像を取りに行く。大きさは読みながら数え、上限を超えたら読むのをやめる。
  # 形式は、Content-Typeではなく中身で確かめる(画像を application/octet-stream で返すサーバがあり、
  # 逆に image/png と名乗るSVGもありうるため)
  def download_image(image_url)
    response = ssrf_safe_get(image_url, timeout: 30, headers: { 'User-Agent' => InstanceConfig.user_agent(:web) },
                                        max_body_size: MAX_IMAGE_SIZE)
    raise "SSRF protection: blocked request to #{image_url}" if response.nil?
    raise "Failed to download image: HTTP #{response.code}" unless response.success?

    content_type = detect_content_type(response.body)
    raise "Unsupported image type: #{content_type}" unless IMAGE_TYPES.include?(content_type)

    response.body
  rescue StandardError => e
    # 相手のサーバが画像を返さない・画像でないものを返した
    Rails.logger.warn "Image download failed for #{image_url}: #{e.class}: #{e.message}"
    raise "画像のダウンロードに失敗しました: #{e.message}"
  end

  def attach_image_to_emoji(emoji, image_data, original_url, folder: 'emoji')
    content_type = detect_content_type(image_data)
    extension = determine_file_extension(content_type, original_url)
    filename = "#{emoji.shortcode}#{extension}"

    attach_image_file(emoji, image_data, filename, content_type, folder: folder)
  rescue StandardError => e
    Rails.logger.error "Failed to attach image to emoji: #{e.class}: #{e.message}"
    raise "画像の添付に失敗しました: #{e.message}"
  end

  def detect_content_type(image_data)
    Marcel::MimeType.for(StringIO.new(image_data))
  end

  def determine_file_extension(content_type, original_url)
    ext = ContentType.extension_for(content_type, fallback: nil)
    if ext
      ".#{ext}"
    else
      extract_extension_from_url(original_url)
    end
  end

  def extract_extension_from_url(url)
    uri = begin
      URI.parse(url)
    rescue StandardError
      nil
    end

    if uri&.path
      File.extname(uri.path).downcase
    else
      '.png' # デフォルト
    end
  end

  def attach_image_file(emoji, image_data, filename, content_type, folder: 'emoji')
    emoji.attach_image_with_folder(
      io: StringIO.new(image_data),
      filename: filename,
      content_type: content_type,
      folder: folder
    )
  end

  def generate_unique_shortcode(base_shortcode)
    counter = 1
    loop do
      candidate = "#{base_shortcode}_#{counter}"
      return candidate unless CustomEmoji.local.exists?(shortcode: candidate)

      counter += 1

      # 無限ループ防止
      raise 'Could not generate unique shortcode' if counter > 1000
    end
  end
end
