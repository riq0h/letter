# frozen_string_literal: true

# 注意書き(CW)のある投稿を、投稿のページのOGPとフィードでどう見せるか。
# Webページの投稿カードでの折りたたみは shared/_post_card_cw・_post_card_sensitive
module ContentWarningHelper
  # 添付の数の数え方。「2枚の画像」のように、数の後に付ける
  ATTACHMENT_COUNT_UNITS = { image: '枚の画像', video: '本の動画', audio: '本のオーディオ' }.freeze

  # 注意書きのある投稿の説明文(meta description・og:description)。本文の代わりに、添付の数と注意書きだけを出す。
  # 「添付: 1枚の画像 · 閲覧注意: 注意書き」のようになる(MastodonのStatusesHelper#status_descriptionと同じ)
  def content_warning_description(post)
    [attachments_summary(post), "閲覧注意: #{post.summary}"].compact.join(' · ')
  end

  # フィードの本文(HTML)。注意書きのある投稿は、本文の前に注意書きと区切り線を置く
  # (MastodonのFormattingHelper#rss_content_prerollと同じ)
  def feed_content_html(post)
    content = auto_link_urls(post.content)
    return content if post.summary.blank?

    safe_join([tag.p(safe_join([tag.strong('閲覧注意:'), ' ', post.summary])), tag.hr, content])
  end

  private

  # 添付の数の要約。動画と音声のほかは、画像として数える(MastodonのStatusesHelper#media_summaryと同じ)
  def attachments_summary(post)
    kinds = post.ordered_media_attachments.map do |media|
      if media.video? then :video
      elsif media.audio? then :audio
      else :image
      end
    end
    counts = ATTACHMENT_COUNT_UNITS.filter_map do |kind, unit|
      count = kinds.count(kind)
      "#{count}#{unit}" if count.positive?
    end
    "添付: #{counts.join(' · ')}" if counts.any?
  end
end
