# frozen_string_literal: true

# 本文からハッシュタグを取り出す(MastodonのExtractor.extract_hashtagsにあたる)。規則はTag::HASHTAG_RE。
# 投稿に付けるタグ(ActivityPubContentProcessor)とリンク(TextLinkingHelper)が食い違わないよう、どちらもここを通す
module HashtagExtractor
  # 段落・改行などブロックの境目になる要素。HTMLから探すときは改行とみなす
  BLOCK_TAG_NAMES = %w[address article aside blockquote br dd div dl dt figcaption figure footer h1 h2 h3 h4 h5 h6
                       header hr li main nav ol p pre section table td th tr ul].freeze
  # 中身から探さない要素。TextLinkingHelper::LINKABLE_TEXT_XPATH がリンクにしない要素(<a>を除く)と同じ
  HIDDEN_TAG_NAMES = %w[script style textarea title xmp iframe noembed noframes noscript plaintext].freeze
  # 空白でも単語の文字でもない文字。名前をここで切るが、直後の#をハッシュタグにはしない
  NAME_BREAK = "\uFFFC"
  HASHTAG_NAME_PREFIX_RE = /\A(?:#{Tag::HASHTAG_NAME_PAT})/

  module_function

  # 平文のハッシュタグの名前を、出てくる順に返す
  def extract_hashtags(text)
    extract_hashtags_with_indices(text).pluck(:hashtag)
  end

  # 平文のハッシュタグを、名前と位置([#の位置, 名前の終わり])にして出てくる順に返す
  def extract_hashtags_with_indices(text)
    return [] unless text&.match?(/[#＃]/)

    text.to_enum(:scan, Tag::HASHTAG_RE).filter_map do
      match = Regexp.last_match
      hashtag = match[1]
      # 「#rubyhttps://…」のように直後にURLが続くときは、末尾のhttp(s)を名前に含めない(Mastodonと同じ)
      hashtag = hashtag.sub(/https?\z/, '')[HASHTAG_NAME_PREFIX_RE] if match.post_match.start_with?('://')
      next if hashtag.nil?

      { hashtag: hashtag, indices: [match.begin(0), match.begin(1) + hashtag.length] }
    end
  end

  def extract_hashtags_from_html(html)
    return [] unless html.to_s.match?(/[#＃]/)

    extract_hashtags(text_with_node_offsets(Nokogiri::HTML5.fragment(html)).first)
  rescue ArgumentError
    # 入れ子が深すぎるなど解析できないHTMLは、リンクにもしないのでタグも付けない
    []
  end

  # HTMLを解析した木から、ハッシュタグを探すための文字列を作る。各テキストノードの始まる位置も返す
  # (キーはノードの pointer_id)。リンクにする側(TextLinkingHelper)も同じ文字列で探す。
  # - ブロックの境目は改行にする。段落の先頭のハッシュタグを拾い、段落の終わりのハッシュタグを次の行とつなげない
  # - リンク(<a>)の始まりも改行にする。他サーバがリンクにしたハッシュタグは、直前に空白がなくても拾う
  # - リンクの終わりと画像(カスタム絵文字)では名前を切る。他サーバの「#ruby」のリンクの直後の「-tail」を名前に含めない
  # - ほかの要素(<span>など)は区切りにしない。Mastodonのハッシュタグのリンク(#<span>ruby</span>)は「#ruby」になる
  # - HIDDEN_TAG_NAMES の要素の中は読まない
  def text_with_node_offsets(node, text = +'', offsets = {})
    node.children.each do |child|
      if child.text?
        offsets[child.pointer_id] = text.length
        text << child.content
      elsif child.element? && HIDDEN_TAG_NAMES.exclude?(child.name)
        text << element_mark(child.name, closing: false)
        text_with_node_offsets(child, text, offsets)
        text << element_mark(child.name, closing: true)
      end
    end
    [text, offsets]
  end

  def element_mark(name, closing:)
    return "\n" if BLOCK_TAG_NAMES.include?(name) || (name == 'a' && !closing)
    return NAME_BREAK if (name == 'a' && closing) || (name == 'img' && !closing)

    ''
  end
  private_class_method :element_mark
end
