# frozen_string_literal: true

# リモート投稿のスレッド(返信)をバックフィルするジョブ。
# 単一ユーザサーバには他人同士の返信が届かないため、スレッド表示を契機に
# FEP-7888のcontextコレクション(優先)またはActivityPub標準のrepliesコレクションを
# 辿って未知の返信を取得する。表示は次回のcontext取得時にローカルDBから反映される。
class BackfillRepliesJob < ApplicationJob
  queue_as :pull

  MAX_ITEMS = 40   # 1回のバックフィルで解決する投稿数の上限
  MAX_PAGES = 3    # コレクションのページ追跡上限
  MAX_DEPTH = 2    # replies経由の再帰深さ(contextは全構成員を含むため再帰不要)
  QUICK_ITEMS = 8  # 同期クイックパスで解決する投稿数の上限

  # 1回のバックフィルで相手のサーバへ取りに行く回数の上限。投稿もコレクションのページも、取れなかったものも数える。
  # 取り込めた投稿の数(MAX_ITEMS)だけで区切ると、取れないURIを並べたコレクションでいつまでも取りに行き続ける
  # (MastodonのFetchAllRepliesWorkerも、取り込めたかどうかではなく、取りに行った数で区切る)
  MAX_FETCHES = 100
  # コレクションの1ページから読む項目の数の上限(MastodonのFetchAllRepliesService::MAX_REPLIES 500 の2倍)
  MAX_PAGE_ITEMS = 1_000

  # 同期クイックパス: スレッド表示のリクエスト内で、期限(deadline)まで返信を解決する。
  # コレクションの取得(期限までしか待たない)+未知アイテムの並列fetch(HTTPはGVLを解放するため並列が効く)、
  # SQLite書き込みは直列。取り切れなかった分は非同期のperformが完全化する
  def quick_pass(target, deadline:)
    unknown = quick_item_uris(target, deadline: deadline).first(QUICK_ITEMS)
    return 0 if unknown.empty? || Time.current >= deadline

    fetched = parallel_fetch(unknown, deadline: deadline)
    resolver = Search::RemoteResolverService.new
    created = 0
    fetched.each do |data|
      break if Time.current >= deadline

      # createは(未知アクターの解決を含み)DB書き込みを伴うため直列に行う
      created += 1 if resolver.import_fetched_status(data)
    end
    created
  end

  def perform(status_id)
    target = ActivityPubObject.find_by(id: status_id, local: false)
    return unless target

    @resolved = 0
    @fetches = 0
    raw = parse_raw(target)

    # contextのコレクションを読めなかったとき(参照できないcontextを出すサーバがある)は、repliesを辿る
    context_url = usable_url(raw['context'])
    if (context_page = context_first_page(context_url))
      walk_pages(context_page, context_url) { |item_uri| resolve_item(item_uri) }
    elsif raw['replies'].present?
      backfill_replies_recursive(target, raw['replies'], depth: 1)
    end

    Rails.logger.info "🧵 Replies backfill for #{target.ap_id}: resolved #{@resolved} posts (#{@fetches} fetches)"
  end

  private

  def parse_raw(object)
    JSON.parse(object.raw_data || '{}')
  rescue JSON::ParserError
    {}
  end

  # クイックパス用: ページ追跡なしで最初のページから、まだ知らない投稿のURIを集める
  def quick_item_uris(target, deadline:)
    raw = parse_raw(target)
    source = usable_url(raw['context'])
    page = first_page(fetch_until(deadline, source), source, deadline: deadline) if source
    # contextのコレクションを読めなかったときは、repliesの最初のページを使う。
    # contextの応答を待って期限を過ぎていたら、repliesは取りに行かない(非同期のperformが辿る)
    unless page.is_a?(Hash) || Time.current >= deadline
      page = first_page(replies_collection(target, raw['replies'], deadline: deadline), target.ap_id, deadline: deadline)
    end
    page.is_a?(Hash) ? unknown_item_uris(page) : []
  end

  # クイックパスのコレクションの取得。期限を過ぎていれば取りに行かず、期限までに答えが無ければ待つのをやめて nil を返す。
  # 取得のtimeoutは接続と読み取りのそれぞれに効き、接続先のアドレスを順に試すこともあるので、
  # 期限で戻ることはtimeoutでなく待ち方で守る(parallel_fetchと同じ)。
  # スレッドでは取得だけを行い、ページの項目をDBと照らすのは呼び出した側で行う
  def fetch_until(deadline, url)
    remaining = deadline - Time.current
    return unless remaining.positive?

    thread = Thread.new do
      Thread.current.report_on_exception = false
      ActivityPubHttpClient.fetch_object(url, timeout: 4)
    end
    return thread.value if thread.join(remaining)

    thread.kill
    nil
  end

  # HTTPフェッチのみ並列化する。期限までに完了したものだけを返し、残りは打ち切る
  def parallel_fetch(uris, deadline:)
    threads = uris.map do |uri|
      Thread.new do
        Thread.current.report_on_exception = false
        # 個々の投稿は名義を検証して取得する(idと取得元の一致)
        ActivityPubHttpClient.fetch_verified(uri, timeout: 4)
      end
    end

    threads.filter_map do |t|
      remaining = deadline - Time.current
      if remaining.positive? && t.join(remaining)
        t.value
      else
        t.kill
        nil
      end
    end
  rescue StandardError
    []
  end

  def usable_url(value)
    value.is_a?(String) && value.start_with?('http') ? value : nil
  end

  # contextのコレクションの、項目を持つ最初のページ(全構成員を含むので、ここから辿る)。読めなければ nil。
  # ページはコレクションと同じホストのものだけを取る
  def context_first_page(collection_url)
    return nil unless collection_url

    count_fetch
    page = first_page(ActivityPubHttpClient.fetch_object(collection_url), collection_url)
    page if page.is_a?(Hash)
  end

  # repliesコレクションを深さ制限付きで再帰的に辿る
  def backfill_replies_recursive(parent, replies_value, depth:)
    return if depth > MAX_DEPTH || budget_exhausted?

    new_objects = []
    each_replies_item(parent, replies_value) do |item_uri|
      obj = resolve_item(item_uri)
      new_objects << obj if obj
    end

    # 取得した返信の、さらに返信を辿る
    new_objects.each do |obj|
      raw = parse_raw(obj)
      backfill_replies_recursive(obj, raw['replies'], depth: depth + 1) if raw['replies'].present?
      break if budget_exhausted?
    end
  end

  def each_replies_item(parent, replies_value, &)
    each_collection_item(replies_collection(parent, replies_value), parent.ap_id, &)
  end

  # 投稿のrepliesコレクション。repliesは「URL文字列」か「firstページをインラインで含むHash」で、URLなら取りに行く。
  # 投稿と違うホストのものは取りに行かない(MastodonのFetchRepliesServiceと同じ)
  def replies_collection(parent, replies_value, deadline: nil)
    usable_url(replies_value) ? fetch_page(replies_value, parent.ap_id, deadline: deadline) : replies_value
  end

  # コレクションのitems/orderedItemsとnextページを辿る。OrderedCollection本体ならfirstページから
  def each_collection_item(collection, reference, &)
    page = first_page(collection, reference)
    walk_pages(page, reference, &) if page.is_a?(Hash)
  end

  # 項目を持つページ。コレクション本体なら、firstのページ(インラインか、取りに行ったもの)
  def first_page(collection, reference, deadline: nil)
    return unless collection.is_a?(Hash)
    return collection if collection['items'].present? || collection['orderedItems'].present?

    first = collection['first']
    first.is_a?(Hash) ? first : fetch_page(first, reference, deadline: deadline)
  end

  def walk_pages(page, reference)
    MAX_PAGES.times do
      break unless page.is_a?(Hash)

      unknown_item_uris(page).each do |uri|
        break if budget_exhausted?

        yield(uri)
      end
      break if budget_exhausted?

      next_page = page['next']
      break if next_page.blank?

      page = next_page.is_a?(Hash) ? next_page : fetch_page(next_page, reference)
    end
  end

  # ページの項目のうち、まだ知らない投稿のhttp(s)のURI。先頭から MAX_PAGE_ITEMS 件までを見る
  def unknown_item_uris(page)
    uris = Array.wrap(page['orderedItems'] || page['items']).first(MAX_PAGE_ITEMS).filter_map do |item|
      usable_url(item.is_a?(Hash) ? item['id'] : item)
    end.uniq
    known = uris.empty? ? Set.new : ActivityPubObject.where(ap_id: uris).pluck(:ap_id).to_set
    uris.reject { |uri| known.include?(uri) }
  end

  # コレクションのページを取る。参照するURI(repliesなら投稿、contextならコレクション自身)と違うホストのページは
  # 取りに行かない(MastodonのJsonLdHelper#fetch_collection_pageと同じ)。期限があれば期限までしか待たない(クイックパス)
  def fetch_page(url, reference, deadline: nil)
    return unless usable_url(url) && ActivityPubOrigin.same_host?(url, reference)

    count_fetch
    deadline ? fetch_until(deadline, url) : ActivityPubHttpClient.fetch_object(url)
  end

  # まだ知らない投稿を取りに行く。取れなくても、取りに行った回数に数える
  def resolve_item(uri)
    count_fetch
    obj = Search::RemoteResolverService.new.resolve_remote_status(uri)
    @resolved += 1 if obj
    obj
  rescue StandardError => e
    Rails.logger.debug { "Replies backfill skipped #{uri}: #{e.message}" }
    nil
  end

  def count_fetch
    @fetches = @fetches.to_i + 1
  end

  def budget_exhausted?
    @resolved.to_i >= MAX_ITEMS || @fetches.to_i >= MAX_FETCHES
  end
end
