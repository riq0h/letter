# frozen_string_literal: true

# アカウントの投稿一覧(GET /api/v1/accounts/:id/statuses)。絞り込みはMastodonのAccountStatusesFilterと同じ
class AccountStatusesQuery
  def initialize(account, current_user = nil, relation = nil)
    @account = account
    @current_user = current_user
    @relation = relation || default_relation
    # filterで足した絞り込み。固定投稿の一覧(pinned_only)にも同じ絞り込みを足す
    @filters = []
  end

  def call
    @relation
  end

  # 固定投稿の一覧。並びは固定した順のままで、max_id・since_id・min_id は投稿のIDの範囲だけを絞る
  def pinned_only(max_id: nil, since_id: nil, min_id: nil)
    refresh_remote_pins unless @account.local?

    pinned_relation = @account.pinned_statuses
                              .includes(object: [:actor, :media_attachments, :tags, :poll, { mentions: :actor }])
                              .joins(:object)

    # 可視性フィルタリングを適用
    pinned_relation = apply_visibility_filters_to_pinned(pinned_relation)
    pinned_relation = @filters.reduce(pinned_relation) { |relation, filter| filter.call(relation) }
    object_id = ActivityPubObject.arel_table[:id]
    lower = min_id.presence || since_id.presence
    pinned_relation = pinned_relation.where(object_id.lt(max_id)) if max_id.present?
    pinned_relation = pinned_relation.where(object_id.gt(lower)) if lower
    pinned_relation.ordered
  end

  # 返信を除く。自分のスレッドの続き(返信先の自分の投稿をさかのぼると、返信でない自分の投稿に行き着く返信)は残す
  def exclude_replies
    filter { |relation| relation.merge(ActivityPubObject.without_replies) }
  end

  # Mastodon 4.6互換: DM(direct)を除外するフラグ
  def exclude_direct
    filter { |relation| relation.where.not(objects: { visibility: 'direct' }) }
  end

  def only_media
    filter { |relation| relation.merge(ActivityPubObject.with_attached_media) }
  end

  # ハッシュタグの付いた投稿だけにする。そのタグがこのサーバに無ければ、何も返さない
  def tagged(name)
    tag = Tag.find_normalized(name)
    filter { |relation| tag ? relation.merge(ActivityPubObject.tagged_with(tag.id)) : relation.none }
  end

  # IDでページングし、新しい順の配列で返す(max_id・since_id・min_id の意味は IdPagination と同じ)
  def page(count, max_id: nil, since_id: nil, min_id: nil)
    IdPagination.page(@relation, count, max_id: max_id, since_id: since_id, min_id: min_id,
                                        column: ActivityPubObject.arel_table[:id])
  end

  def exclude_pinned(pinned_ids)
    return self if pinned_ids.empty?

    @relation = @relation.where.not(id: pinned_ids)
    self
  end

  def with_includes
    @relation = @relation.includes(:poll, :actor, :media_attachments, :tags, mentions: :actor)
    self
  end

  def ordered
    @relation = @relation.order(id: :desc)
    self
  end

  def limit(count)
    @relation = @relation.limit(count)
    self
  end

  private

  attr_reader :account, :current_user

  # 投稿の一覧と固定投稿の一覧の両方に使う絞り込みを足す。どちらの問い合わせにも投稿の表(objects)があるので、
  # 条件はその表の列で書く
  def filter(&block)
    @filters << block
    @relation = yield(@relation)
    self
  end

  def default_relation
    relation = @account.objects.where(object_type: %w[Note Question])
                       .where(local: [true, false])

    apply_visibility_filters(relation)
  end

  def apply_visibility_filters(relation)
    # 常にダイレクトメッセージを除外
    relation = relation.where.not(visibility: 'direct')

    relation.where(visibility: allowed_visibility_levels)
  end

  def apply_visibility_filters_to_pinned(pinned_relation)
    # 常にダイレクトメッセージを除外
    pinned_relation = pinned_relation.where.not(objects: { visibility: 'direct' })

    pinned_relation.where(objects: { visibility: allowed_visibility_levels })
  end

  # リモートアクターのピン留めを、前回の取得から間が空いていれば取り直す
  # (FeaturedCollectionFetcher::REFRESH_INTERVAL、取得できなかったときは RETRY_INTERVAL)。
  # 記録があれば今の記録をそのまま返し、取り直しはジョブに任せる(遅いサーバにリクエストを待たせないため)。
  # 記録が無いとき(初めて開いたときや、ピン留めが無いとき)だけ、このリクエストの中で取り直して表示する
  def refresh_remote_pins
    fetcher = FeaturedCollectionFetcher.new
    if @account.pinned_statuses.exists?
      fetcher.sync_later_if_stale(@account)
    else
      fetcher.sync_if_stale(@account)
    end
  end

  def allowed_visibility_levels
    if current_user
      if current_user == account || Follow.exists?(actor: current_user, target_actor: account, accepted: true)
        # 自分のアカウント or フォロー中の場合：public, unlisted, private を表示
        %w[public unlisted private]
      else
        # フォローしていない場合：public, unlisted のみ表示
        %w[public unlisted]
      end
    else
      # 未認証ユーザ：public のみ表示
      %w[public]
    end
  end
end
