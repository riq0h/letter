# frozen_string_literal: true

# このサーバの投稿の replies コレクション。投稿の文書に埋め込む形(embedded)と、
# GET /users/:username/posts/:id/replies で返すページ(page)を作る。
# 他サーバはこれをたどって、スレッドの続きと返信を集める(Mastodonは投稿を受け取ったときと、投稿を開いたとき)。
# 形と規則は Mastodon の NoteSerializer#replies・ActivityPub::RepliesController と同じ:
# - 載せるのは、このサーバに保存されている公開・未収載の返信(フォロワー限定・DMは載せない)
# - 作者自身の返信(スレッドの続き)を先に、ほかの人の返信(only_other_accounts)を後に、どちらもidの古い順に並べる
# - ほかの人の返信からは、停止中のアカウントのものを除く。作者がブロックした相手・ドメインブロックしたサーバの
#   アカウントのものも除く(1人用のサーバでは、所有者のブロックがMastodonの管理者による停止に当たる)
# 項目はどれも投稿のURI(Mastodonは同じサーバの返信だけ文書ごと載せるが、受け取る側が使うのはidだけ)
class RepliesCollectionSerializer
  # 1ページの件数(MastodonのActivityPub::RepliesController::DESCENDANTS_LIMIT)
  PAGE_SIZE = 60
  # 投稿の文書に埋め込む、作者自身の返信の件数(Mastodonの self_replies(5))
  EMBEDDED_SIZE = 5
  VISIBILITIES = %w[public unlisted].freeze

  # 返信を返信先で引く索引を名指しする。プランナに任せると、idの順に読める索引(作者の投稿すべて、または投稿すべて)を
  # 選んで、返信の無い投稿でも端まで読むことがある。索引を消すときはここも直す
  REPLIES_SOURCE = Arel.sql('"objects" INDEXED BY "index_objects_on_in_reply_to_ap_id"')

  NOT_BLOCKED_SQL = <<~SQL.squish
    NOT EXISTS (
      SELECT 1 FROM blocks WHERE blocks.actor_id = :author_id AND blocks.target_actor_id = objects.actor_id
    ) AND NOT EXISTS (
      SELECT 1 FROM domain_blocks
      WHERE domain_blocks.actor_id = :author_id
        AND domain_blocks.domain IN (LOWER(actors.domain), LOWER(actors.server_host))
    )
  SQL

  def initialize(object)
    @object = object
  end

  def id
    @id ||= "#{Rails.application.config.activitypub.base_url}/users/#{@object.actor.username}/posts/#{@object.id}/replies"
  end

  # 投稿の文書に埋め込む形。最初のページに作者自身の返信を EMBEDDED_SIZE 件まで載せ、続きを next で示す
  # (作者自身の返信があれば、その続きのページ。無ければ、ほかの人の返信のページ)
  def embedded
    rows = self_replies.limit(EMBEDDED_SIZE).pluck(:id, :ap_id)
    last_id = rows.last&.first

    {
      'id' => id,
      'type' => 'Collection',
      'first' => {
        'type' => 'CollectionPage',
        'next' => last_id ? page_url(min_id: last_id) : page_url(only_other_accounts: true),
        'partOf' => id,
        'items' => rows.map(&:second)
      }
    }
  end

  # /replies で返すページ。min_id より新しい返信を PAGE_SIZE 件まで載せる。only_other_accounts が真ならほかの人の返信、
  # 偽か、付いていなければ(nil)作者自身の返信。ページのidには、求められたときの絞り込みをそのまま載せる。
  # 作者自身の返信のページは、件数が PAGE_SIZE に届いたら自身の返信の続きを、届かなければほかの人の返信の
  # 最初のページを next にする。ほかの人の返信のページは、件数が PAGE_SIZE に届いたときだけ next を付ける
  def page(only_other_accounts: nil, min_id: nil)
    scope = only_other_accounts ? other_replies : self_replies
    scope = scope.where('objects.id > ?', min_id) if min_id.present?
    rows = scope.limit(PAGE_SIZE).pluck(:id, :ap_id)

    {
      'id' => page_url(min_id: min_id, only_other_accounts: only_other_accounts),
      'type' => 'CollectionPage',
      'next' => next_page_url(rows, only_other_accounts),
      'partOf' => id,
      'items' => rows.map(&:second)
    }.compact
  end

  private

  def replies
    ActivityPubObject.from(REPLIES_SOURCE)
                     .where(in_reply_to_ap_id: @object.ap_id, visibility: VISIBILITIES)
                     .reorder(:id)
  end

  def self_replies
    replies.where(actor_id: @object.actor_id)
  end

  def other_replies
    replies.where.not(actor_id: @object.actor_id)
           .joins(:actor)
           .where(actors: { suspended: [false, nil] })
           .where(NOT_BLOCKED_SQL, author_id: @object.actor_id)
  end

  def next_page_url(rows, only_other_accounts)
    full = rows.size >= PAGE_SIZE
    last_id = rows.last&.first

    if only_other_accounts
      page_url(min_id: last_id, only_other_accounts: true) if full
    elsif full
      page_url(min_id: last_id, only_other_accounts: false)
    else
      page_url(only_other_accounts: true)
    end
  end

  def page_url(**filters)
    "#{id}?#{filters.compact.merge(page: true).to_query}"
  end
end
