# frozen_string_literal: true

# 自分の投稿の本文を、編集で書き直すための文に戻す(Mastodonの GET /api/v1/statuses/:id/source の text と、
# 削除の応答の text)。Mastodonは書かれた文を保存しているが、letterはリンクにしたHTMLだけを保存しているので、
# HTMLを解析して戻す(属性の順や、リンクの中の要素によらない)。
# - メンションのリンクは @username@domain(このサーバのアカウントは @username)。投稿に記録したメンションの相手か、
#   リンク先のアカウントを知っていれば、その acct を使う(Mastodonの source も @acct の形)。
#   どちらも無ければ、表示の @username とリンク先のホストから作る
# - ハッシュタグのリンクは #名前、URLのリンクはリンク先のURL(リンクの表示は https:// を省いている)
# - <br> は改行、段落の区切りは空行。画像(カスタム絵文字)は代替テキスト(:shortcode:)
class StatusSourceText
  def initialize(status)
    @status = status
  end

  def text
    html = @status.content.to_s
    return '' if html.blank?

    text_of(Nokogiri::HTML5.fragment(html)).strip
  rescue ArgumentError
    # 入れ子が深すぎるなど、解析できないHTMLは、タグを除いた文字にする
    CGI.unescapeHTML(html.gsub(/<br\s*\/?>/i, "\n").gsub(/<[^>]+>/, '')).strip
  end

  private

  def text_of(node)
    node.children.map { |child| paragraph_gap?(child) ? '' : node_text(child) }.join
  end

  def node_text(node)
    return node.text if node.text?
    return '' unless node.element?

    case node.name
    when 'br' then "\n"
    when 'p' then "#{text_of(node)}\n\n"
    when 'a' then link_text(node)
    when 'img' then node['alt'].to_s
    else text_of(node)
    end
  end

  # 段落と段落の間にある、HTMLを整えるための空白
  def paragraph_gap?(node)
    node.text? && node.text.strip.empty? && [node.previous_sibling, node.next_sibling].any? { |sibling| sibling&.name == 'p' }
  end

  def link_text(link)
    classes = link['class'].to_s.split
    return link.text if classes.include?('hashtag')
    return mention_text(link) if classes.include?('mention')

    href = link['href'].to_s
    href.match?(/\Ahttps?:\/\//i) ? href : link.text
  end

  def mention_text(link)
    href = link['href']
    actor = mentioned_actors_by_url[href] || linked_actor(href)
    return "@#{actor.acct}" if actor

    name = link.text.strip.delete_prefix('@')
    host = ActivityPubOrigin.host_of(href)
    return "@#{name}" if name.include?('@') || host.nil? || ActivityPubOrigin.same_host?(href, Rails.application.config.activitypub.base_url)

    "@#{name}@#{host}"
  end

  def mentioned_actors_by_url
    @mentioned_actors_by_url ||= @status.mentioned_actors.index_by(&:ap_id)
  end

  # メンションを記録しなかったリンク(ブロックした相手など)の、リンク先のアカウント。
  # リンク先のホストと acct のドメインが違うアカウントもあるので、ホストから作るより先に探す
  def linked_actor(href)
    Actor.find_by(ap_id: href) if href.present?
  end
end
