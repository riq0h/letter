# frozen_string_literal: true

xml.instruct! :xml, version: '1.0'
xml.rss :version => '2.0', 'xmlns:content' => 'http://purl.org/rss/1.0/modules/content/' do
  xml.channel do
    # タグ別のフィード(user_tagged)では、題名にタグを添える
    xml.title @tag ? "#{@actor.username} ##{@tag.displayed_name} | #{blog_title}" : "#{@actor.username} | #{blog_title}"
    xml.description @actor.note.present? ? html_to_plain_text(@actor.note) : "#{@actor.display_name.presence || @actor.username}の投稿フィード"
    xml.link profile_url(@actor.username)
    xml.language 'ja'
    xml.lastBuildDate (@posts.first&.published_at || Time.current).rfc822
    xml.generator 'letter'

    @posts.each do |post|
      xml.item do
        # 注意書き(CW)のある投稿は、題名に本文を出さず、注意書きにする
        xml.title post.summary.present? ? post.summary.truncate(100) : html_to_plain_text(post.content).truncate(100)
        xml.description do
          xml.cdata! feed_content_html(post)
        end
        xml.pubDate post.published_at.rfc822
        xml.link post_html_url(@actor.username, post.id)
        xml.guid post_html_url(@actor.username, post.id), isPermaLink: 'true'
        xml.author "#{@actor.display_name.presence || @actor.username} <noreply@#{request.host}>"

        # メディア添付があれば追加
        if post.ordered_media_attachments.any?
          post.ordered_media_attachments.each do |media|
            xml.enclosure url: media.url, type: media.content_type, length: 0
          end
        end
      end
    end
  end
end
