# frozen_string_literal: true

module SearchStatusSerializer
  include PollSerializer
  include MediaSerializer
  include TextLinkingHelper
  include StatusSerializer

  def serialized_status(status)
    base_status_data(status).merge(
      additional_status_data(status)
    )
  end

  private

  def base_status_data(status)
    {
      id: status.id.to_s,
      created_at: status.published_at.iso8601,
      in_reply_to_id: nil,
      in_reply_to_account_id: nil,
      sensitive: status.sensitive || false,
      spoiler_text: status.summary || '',
      visibility: status.visibility || 'public',
      language: status.language,
      uri: status.ap_id,
      url: status.public_url
    }
  end

  def additional_status_data(status)
    {
      replies_count: 0,
      reblogs_count: 0,
      favourites_count: 0,
      reblogged: false,
      favourited: false,
      muted: false,
      bookmarked: false,
      pinned: false,
      content: parse_content_for_search(status),
      reblog: nil,
      application: nil,
      account: serialized_account(status.actor),
      media_attachments: serialized_media_attachments(status),
      mentions: [],
      tags: [],
      emojis: serialized_emojis(status),
      card: nil,
      poll: serialize_poll_base(status.poll)
    }
  end

  def parse_content_for_search(status)
    return '' if status.content.blank?

    content_with_shortcodes = parse_content_links_only(status.content)
    # APIの出力なので、先に許可リストで無害化してからリンクを付ける
    auto_link_urls(StrictHtmlSanitizer.sanitize(content_with_shortcodes))
  end
end
