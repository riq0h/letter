# frozen_string_literal: true

# Webフロントの投稿カードで、返信であることを示す1行(返信先)を作るヘルパ
module ReplyContextHelper
  # 「続き：」の後に出す、返信先の本文の長さの上限(文字数。結合した絵文字などは1文字に数える)
  REPLY_CONTEXT_EXCERPT_LENGTH = 60
  # 本文を行に分ける位置(改行と、ブロックの終わり)
  REPLY_CONTEXT_LINE_BREAKS = /<br\s*\/?>|<\/(?:p|li|div|blockquote|h[1-6])>/i

  # 返信でなければ nil。返信なら { label: 表示する文, excerpt: 返信先の本文の抜粋(出さないときは nil),
  # url: リンク先(リンクにしないときは nil) }
  def reply_context_for(post)
    return if post.in_reply_to_ap_id.blank?

    parent = post.reply_parent
    return { label: '返信', excerpt: nil, url: reply_context_external_url(post.in_reply_to_ap_id) } unless parent&.actor

    if parent.actor_id == post.actor_id
      own_thread_reply_context(parent)
    else
      { label: "#{actor_handle(parent.actor)} への返信", excerpt: nil, url: reply_context_parent_url(parent) }
    end
  end

  private

  # 自分の投稿への返信(スレッドの続き)。返信先の本文を出すのは、公開・未収載で、注意書き(CW)の無いものだけ
  def own_thread_reply_context(parent)
    excerpt = reply_context_excerpt(parent) if parent.publicly_accessible? && parent.summary.blank?
    { label: '続き', excerpt: excerpt, url: reply_context_parent_url(parent) }
  end

  # 返信先の本文の最初の行。続きがあれば「…」を付ける。本文に添えられた引用元へのリンクだけの表示
  # (quote-inlineクラスの要素)は除く
  def reply_context_excerpt(parent)
    html = parent.content.to_s.gsub(TextLinkingHelper::QUOTE_INLINE_BLOCK, '')
    text = CGI.unescapeHTML(strip_tags(html.gsub(REPLY_CONTEXT_LINE_BREAKS, "\n")).to_str)
    lines = text.split(/\R/).map(&:squish).compact_blank
    return if lines.empty?

    characters = lines.first.grapheme_clusters
    shortened = characters.first(REPLY_CONTEXT_EXCERPT_LENGTH).join
    characters.size > REPLY_CONTEXT_EXCERPT_LENGTH || lines.size > 1 ? "#{shortened}…" : shortened
  end

  # 返信先の投稿のページ。訪問者が開けない投稿(フォロワー限定・DM)と、http(s)でないURLは、リンクにしない
  def reply_context_parent_url(parent)
    return unless parent.publicly_accessible?

    url = quoted_post_url(parent)
    url == '#' ? nil : url
  end

  # このサーバに保存していない返信先。http(s)のURLのときだけリンクにする。このサーバのURL
  # (消した投稿など、開いても見つからないもの)はリンクにしない
  def reply_context_external_url(url)
    safe_url = safe_external_url(url)
    return if safe_url == '#'
    return if ActivityPubOrigin.same_host?(safe_url, Rails.application.config.activitypub.base_url)

    safe_url
  end
end
