# frozen_string_literal: true

module EmojiFiltering
  extend ActiveSupport::Concern

  private

  # 一覧は新しいものから並べ、同じ時刻の絵文字は id で順を決める(ページの間で順番がぶれない)。
  # 他サーバの絵文字は id の順だけで並べる。表を id の逆順に読めば全部を読んでから並べ替えることがなく、
  # 絞り込みが無ければ1ページ分で読み終わる(id は記録した順の連番なので、見える順番は作った順と同じ)。
  # このサーバの絵文字は作った時刻の順にする。id の順だけにすると、統計(sqlite_stat1)が無いときに
  # プランナがこのサーバの絵文字だけの部分索引を使わず、表を id の逆順に最後まで読むため。
  # 画像の添付と blob は、行ごとに読まずにまとめて読む
  def base_emoji_scope_for_tab(tab)
    scope = CustomEmoji.includes(image_attachment: :blob)

    case tab
    when 'remote'
      scope.remote.order(id: :desc)
    else
      scope.local.order(created_at: :desc, id: :desc) # デフォルトはローカル（'local'タブまたは他の値）
    end
  end

  def apply_emoji_filters(scope)
    scope = filter_by_category(scope)
    scope = filter_by_search(scope)
    scope = filter_by_domain(scope)
    scope = filter_by_enabled(scope)
    paginate_emojis(scope)
  end

  # 「有効のみ」(true)・「無効のみ」(false)の絞り込み。それ以外の値は絞り込まない
  def filter_by_enabled(scope)
    case params[:enabled]
    when 'true' then scope.where(disabled: false)
    when 'false' then scope.where(disabled: true)
    else scope
    end
  end

  # 一覧の絞り込みとページの位置。一覧の中の操作の後、同じ一覧へ戻るのに使う
  def emoji_list_params
    params.permit(:tab, :q, :category, :domain, :enabled, :page).to_h.compact_blank
  end

  def filter_by_category(scope)
    return scope if params[:category].blank?

    scope.where(category_id: params[:category])
  end

  def filter_by_search(scope)
    return scope if params[:q].blank?

    sanitized_q = ActiveRecord::Base.sanitize_sql_like(params[:q])
    search_term = "%#{sanitized_q}%"
    scope.where("shortcode LIKE ? ESCAPE '\\' OR category_id LIKE ? ESCAPE '\\'", search_term, search_term)
  end

  def filter_by_domain(scope)
    return scope if params[:domain].blank?

    scope.where(domain: params[:domain])
  end

  # 一覧の終わりより先のページを指されたら、最後のページを出す(最後のページの絵文字を消し切った後に戻る場合)
  def paginate_emojis(scope)
    page = scope.page(params[:page]).per(50)
    page.out_of_range? && page.total_pages.positive? ? scope.page(page.total_pages).per(50) : page
  end
end
