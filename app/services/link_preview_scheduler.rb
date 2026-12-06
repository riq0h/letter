# frozen_string_literal: true

# 投稿のリンクプレビューの取得を予約する。取りに行くのは、表示に使う先頭のURLだけ
# (APIの card と Web のカードは、extract_urls_from_content の先頭のURLのプレビューを出す)。
# MastodonのLinkCrawlWorker(FetchLinkCardService)と同じく、1つの投稿につき1つのURLだけを取りに行く
class LinkPreviewScheduler
  include TextLinkingHelper

  # 他サーバの投稿では、取りに行くまでの時間(秒)をばらつかせる。同じ投稿を受け取ったサーバが、リンク先へ
  # 一斉に取りに行かないようにする(Mastodonは1分まで。その2倍)
  REMOTE_DELAY = (1..120)
  # 同じURLの取得を重ねて予約しない時間。同じリンクの投稿が続けて届いても、取りに行くのは1回にする
  DEDUP_TTL = 10.minutes

  # data は他サーバから届いた投稿の文書。引用を宣言しているかどうかを見るのに使う
  def self.schedule(object, data = nil)
    new(object, data).schedule
  end

  # 表示をきっかけに積むジョブの優先度。数の小さいほうが先に実行されるので、
  # 受信や配送のジョブ(既定の0)を先に流す
  DISPLAY_PRIORITY = 10

  # 表示のときに、記録が無いか古いURLの取得を予約する。同じURLを続けて表示しても、予約は1回にする
  def self.refresh_later(url)
    return unless claim(url)

    FetchLinkPreviewJob.set(priority: DISPLAY_PRIORITY).perform_later(url)
  rescue StandardError => e
    Rails.logger.error "Failed to schedule link preview refresh: #{e.message}"
  end

  # このURLの取得を予約する番を取る。DEDUP_TTL の間は、1回だけ true を返す
  def self.claim(url)
    Rails.cache.write("link_preview_scheduled:#{Digest::SHA256.hexdigest(url)}", true,
                      expires_in: DEDUP_TTL, unless_exist: true)
  end

  def initialize(object, data = nil)
    @object = object
    @data = data
  end

  def schedule
    url = preview_url
    # 記録が古いとき、取得できなかったURLの記録の期限が切れたときは取り直す
    return if url.nil? || LinkPreview.find_by(url: url)&.fresh?

    if @object.local?
      FetchLinkPreviewJob.perform_later(url, @object.id)
    else
      schedule_remote(url)
    end
  rescue StandardError => e
    Rails.logger.error "Failed to schedule link preview for object #{@object.id}: #{e.message}"
  end

  private

  def preview_url
    return nil if @object.content.blank?
    # 他サーバの投稿は、添付か引用があれば取りに行かない(MastodonのFetchLinkCardServiceと同じ)
    return nil if !@object.local? && (@object.media_attachments.exists? || quote?)

    extract_urls_from_content(@object.content).first
  end

  # 引用元がこちらに保存されていなくても、届いた文書が引用を宣言していれば引用として扱う
  def quote?
    (@data.is_a?(Hash) && QuotePost::QUOTE_KEYS.any? { |key| @data[key].present? }) || @object.quote_posts.exists?
  end

  def schedule_remote(url)
    return unless self.class.claim(url)

    FetchLinkPreviewJob.set(wait: rand(REMOTE_DELAY).seconds).perform_later(url, @object.id)
  end
end
