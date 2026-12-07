# frozen_string_literal: true

# 長さの上限で切ったHTMLを、整ったHTMLに組み立て直す。切り口で切れたタグは捨て、開いたままの要素は閉じる。
# 閉じるタグなどを足して上限を超える分は、末尾の文字・要素から削る。
# Mastodonは切った値をそのまま持ち、出力のたびに Sanitize で組み立て直す。ここでは保存する前に組み立て直す。
# 無害化はしない(出力するときに StrictHtmlSanitizer が行う)
class TruncatedHtml
  # 終了タグを書かない要素(HTMLの void elements)
  VOID_ELEMENTS = %w[area base basefont bgsound br col embed frame hr img input keygen link meta param source track wbr].freeze

  class << self
    # limit 文字以内の、整ったHTMLを返す
    def close(html, limit:)
      fragment = Nokogiri::HTML5.fragment(html)

      loop do
        # to_html は子を1つずつ書き出すので、子の多い断片では遅い。serialize は全体を一度に書き出す(結果は同じ)
        closed = fragment.serialize
        excess = closed.length - limit
        return closed unless excess.positive?

        drop_from_end(fragment, excess)
      end
    rescue ArgumentError
      # 入れ子が深すぎるなど、解析できないHTMLは空にする(Mastodonの HtmlAwareFormatter と同じ)
      ''
    end

    private

    # 末尾から、書き出した長さで excess 文字以上を取り除く
    def drop_from_end(fragment, excess)
      leaf = last_leaf(fragment)

      while excess.positive? && leaf
        length = written_length(leaf)
        # 文字は、書き出すと1文字かそれより長くなる(& は &amp; になる)ので、excess 文字を削れば足りる
        return leaf.content = leaf.content.slice(0, length - excess) if leaf.text? && length > excess

        following = leaf_before(leaf, fragment)
        leaf.unlink
        excess -= length
        leaf = following
      end
    end

    # 子を持たないノードを書き出したときの長さの見積もり(ノードごとに書き出して数えると遅い)。
    # 要素はタグの長さ(属性は数えない)、文字・コメントは中身の長さ。実際のほうが長いぶんは、多めに削ることになる
    def written_length(leaf)
      return leaf.content.length unless leaf.element?

      name = leaf.name
      VOID_ELEMENTS.include?(name) ? name.length + 2 : (name.length * 2) + 5
    end

    # いちばん最後に書き出される、子を持たないノード
    def last_leaf(node)
      node = node.children.last while node.child
      node unless node.fragment?
    end

    # leaf を取り除いたあとで、いちばん最後に書き出されるノード。前に兄弟がいればその中の最後、
    # いなければ(子がいなくなる)親
    def leaf_before(leaf, fragment)
      return last_leaf(leaf.previous_sibling) if leaf.previous_sibling

      leaf.parent unless leaf.parent == fragment
    end
  end
end
