# frozen_string_literal: true

# 検索操作を担当するInteractor
# 複雑な検索ビジネスロジックを単一の責任で管理
class SearchInteractor
  class Result < OrganizerResult
    attr_reader :results

    def initialize(success:, results: nil, error: nil)
      @results = results
      super(success: success, error: error)
    end
  end

  # 既定の件数はMastodon(Api::V2::SearchController)と同じ20件。上限はMastodonの40件より広い80件
  DEFAULT_LIMIT = 20
  MAX_LIMIT = 80

  def self.search(params, current_user)
    new(params, current_user).search
  end

  def initialize(params, current_user)
    @params = params
    @current_user = current_user
    @remote_resolver = Search::RemoteResolverService.new
  end

  # - URLは、このサーバのものか resolve のときに、指しているアカウントか投稿だけを返す
  #   (MastodonのSearchServiceと同じ)。resolve のときは、このサーバが持っているコレクションも返す
  # - それ以外は、アカウント・投稿・ハッシュタグをそれぞれ検索語として探す
  # 検索語が空なら、空の結果を返す(MastodonのSearchServiceと同じ)
  def search
    return success(empty_results) if search_query.blank?

    resource = url_query? ? url_resource : nil
    search_results = if resource
                       url_resource_results(resource)
                     elsif url_query? && resolve_remote?
                       empty_results
                     else
                       {
                         accounts: account_searchable? ? search_accounts : [],
                         statuses: status_searchable? ? search_statuses : [],
                         hashtags: hashtag_searchable? ? search_hashtags : [],
                         collections: []
                       }
                     end

    success(search_results)
  rescue StandardError => e
    Rails.logger.error "Search operation failed: #{e.class}: #{e.message}"
    failure(e.message)
  end

  private

  attr_reader :params, :current_user, :remote_resolver

  def success(results)
    Result.new(success: true, results: results)
  end

  def failure(error)
    Result.new(success: false, error: error)
  end

  # コレクションは、検索語では探さない。URLで指したときだけ返す(Mastodonと同じ)
  def empty_results
    { accounts: [], statuses: [], hashtags: [], collections: [] }
  end

  # URLの指すものが見つかったときは、それだけを結果にする。
  # type の指定と種類が合わないとき、2ページ目以降のときは何も返さない
  def url_resource_results(resource)
    kind = case resource
           when Actor then :accounts
           when Collection then :collections
           else :statuses
           end
    results = empty_results
    results[kind] = [resource] if (search_type.blank? || search_type == kind.to_s) && !search_offset.positive?
    results
  end

  # このサーバのURLは記録から探す。他サーバのURLは、resolve のときだけ取りに行く
  def url_resource
    if local_url_query?
      local_url_resource
    elsif resolve_remote?
      known_collection || remote_resolver.resolve_remote_url(search_query)
    end
  end

  # このサーバが持っている他サーバのコレクション(載っているもの)を、id かページのURLで探す。持ち主が
  # 凍結されたものと、持ち主が検索した人をブロックしているものは返さない(MastodonのCollectionPolicy#show?と同じ)
  def known_collection
    collection = Collection.find_by(uri: search_query) || Collection.find_by(url: search_query)
    return if collection.nil?
    return if collection.account.suspended? || collection.account.blocking?(current_user)

    collection
  end

  # アカウントは id(/users/名前)かプロフィールのページ(/@名前)で、投稿は id(ap_id)か投稿のページ(/@名前/<id>)で探す。
  # 投稿は、検索した人が見られるものだけを返す(MastodonのResolveURLService#check_local_statusと同じ)。
  # 経路は問い合わせの文字列と # の後ろを除いて見る(Mastodonのrecognize_pathと同じ)
  def local_url_resource
    path = search_query.delete_prefix(Rails.application.config.activitypub.base_url).split(/[?#]/, 2).first.to_s
    if (match = path.match(/\A\/(?:users\/|@)([^\/?#]+)\/?\z/))
      Actor.find_handle(match[1])
    else
      status = local_status_by_page_path(path) || ActivityPubObject.find_by(ap_id: search_query, local: true)
      status if status&.visible_to?(current_user)
    end
  end

  # 投稿のページ(/@名前/<id>)は、名前がその投稿の作者のときだけ引く(投稿のページを開くときと同じ)
  def local_status_by_page_path(path)
    match = path.match(/\A\/@([^\/?#]+)\/(\d+)\/?\z/)
    return unless match

    author = Actor.find_handle(match[1])
    ActivityPubObject.find_by(id: match[2], actor: author, local: true) if author
  end

  def search_accounts
    AccountSearchService.new(current_user, remote_resolver: remote_resolver)
                        .call(search_query, limit: result_limit, offset: search_offset, resolve: resolve_remote?,
                                            following: truthy_param?(:following))
  end

  def search_hashtags
    tag_query = Tag.normalize(search_query.delete_prefix('#'))
    return [] if tag_query.blank?

    # 名前の前方一致(MastodonのTag.search_forと同じ)。名前は小文字で保存されていて、一意索引で探せる
    Tag.where(name: tag_query...(tag_query + AccountSearchService::RANGE_END))
       .order(usage_count: :desc, name: :asc)
       .offset(search_offset)
       .limit(result_limit)
       .to_a
  end

  def search_statuses
    search_query_obj = SearchQuery.new(
      query: search_query,
      since_time: parse_time(params[:since]),
      until_time: parse_time(params[:until]),
      limit: result_limit,
      offset: search_offset,
      current_user: current_user
    )

    results = search_query_obj.search
    return [] if results.empty?

    # 文字列IDが返された場合はActivityPubObjectに変換
    if results.first.is_a?(String)
      ActivityPubObject.where(id: results).includes(ActivityPubObject::STATUS_INCLUDES).order('objects.id DESC')
    else
      results
    end
  end

  def account_searchable?
    type_allows?('accounts')
  end

  # アカウントの表記(@ を含む1語)と # で始まる語は、投稿の本文として探さない
  def status_searchable?
    type_allows?('statuses') && !search_query.start_with?('#') &&
      !(search_query.include?('@') && !search_query.match?(/[[:space:]]/))
  end

  def hashtag_searchable?
    type_allows?('hashtags')
  end

  def type_allows?(type)
    search_type.blank? || search_type == type
  end

  def search_query
    @search_query ||= AccountIdentifier.downcase_url_scheme(params[:q].to_s.strip)
  end

  def search_type
    params[:type]&.to_s
  end

  # 種類を指定しない検索は、常に先頭から返す(Mastodonと同じ)
  def search_offset
    search_type.blank? ? 0 : [params[:offset].to_i, 0].max
  end

  def resolve_remote?
    truthy_param?(:resolve) && current_user.present?
  end

  # 真偽値のパラメータ。"true"・"1" などを真と読む(Mastodonの truthy_param? と同じ)
  def truthy_param?(key)
    ActiveModel::Type::Boolean.new.cast(params[key]) == true
  end

  def url_query?
    AccountIdentifier.url_query?(search_query)
  end

  def local_url_query?
    base_url = Rails.application.config.activitypub.base_url
    search_query == base_url || search_query.start_with?("#{base_url}/")
  end

  def result_limit
    AccountSearchService.clamp_limit(params[:limit], default: DEFAULT_LIMIT, max: MAX_LIMIT)
  end

  def parse_time(time_param)
    return nil if time_param.blank?

    Time.zone.parse(time_param)
  rescue ArgumentError
    nil
  end
end
