# frozen_string_literal: true

class ActivityPubObject < ApplicationRecord
  include SnowflakeIdGeneration
  include RemoteLocalHelper
  include ActionView::Helpers::SanitizeHelper
  include TextLinkingHelper
  include ActivityDeliveryHelper

  self.table_name = 'objects'

  # === 定数 ===
  OBJECT_TYPES = %w[Note Article Image Video Audio Document Page Question Vote].freeze
  VISIBILITY_LEVELS = %w[public unlisted private direct].freeze
  # 1つの投稿の添付の数の上限。インスタンス情報で知らせる数(max_media_attachments)と、他サーバの投稿から
  # 取り込む数の上限に使う(MastodonのStatus::MEDIA_ATTACHMENTS_LIMITに当たる。Mastodonは4)
  MEDIA_ATTACHMENTS_LIMIT = 16
  # APIで投稿(Status)として返すときに、まとめて読んでおく関連。作者のアバター・ヘッダーと、添付のファイル・
  # サムネイルの記録まで読むので、投稿や添付が増えても問い合わせの数は増えない。投稿を返す一覧はこれを使う
  STATUS_INCLUDES = {
    actor: { avatar_attachment: :blob, header_attachment: :blob },
    media_attachments: { file_attachment: :blob, thumbnail_attachment: :blob },
    poll: [], tags: [], mentions: :actor
  }.freeze
  # 公開のWebページの投稿カードで、まとめて読んでおく関連。作者のアバター、添付のファイル・サムネイル、
  # 引用元の投稿とその作者・添付まで読む
  WEB_CARD_INCLUDES = {
    actor: { avatar_attachment: :blob },
    media_attachments: { file_attachment: :blob, thumbnail_attachment: :blob },
    quote_posts: {
      quoted_object: { actor: { avatar_attachment: :blob }, media_attachments: { file_attachment: :blob, thumbnail_attachment: :blob } }
    }
  }.freeze
  # 編集のトランザクションがデータベースのロックで失敗したときにやり直す回数
  EDIT_LOCK_RETRIES = 3
  # 取得して取り込んだ投稿を新着として配るのは、この時間内に投稿されたものだけ(Mastodonの REAL_TIME_WINDOW は6時間。その2倍)
  REALTIME_WINDOW = 12.hours
  # 投稿日時から作ったIDが既にあるIDと重なったときに、作り直す回数
  ID_COLLISION_RETRIES = 5
  # without_repliesで、返信先の自分の投稿をさかのぼる段数の上限。返信先が循環していても、極端に長いスレッドでも
  # 問い合わせが重くならないように区切る。上限まで自分の投稿が続いたときは、スレッドの続きとして残す
  SELF_THREAD_DEPTH_LIMIT = 100

  # 保存の前に取りに行った、本文のメンションのアカウント(MentionAccountResolver#resolve の結果)
  attr_accessor :resolved_mention_actors
  # 本文(content)に、クライアントが書いた文(Mastodon APIの status)を入れたとき true(StatusCreationService・編集)。
  # 文はプレーンテキストで、< や > があってもHTMLとして扱わない(Mastodonと同じ)。保存の後に、エスケープして
  # リンクにした形を content に保存する(ActivityPubContentProcessor#process_text_content)
  attr_accessor :content_from_client
  # 他サーバから取得して取り込むとき true(検索・ブーストの対象・返信の親・引用元・ピン留め)。IDを投稿日時から
  # 作り、古い投稿は新着として配らない。相手のサーバから届いた投稿(Create)は、届いた時刻のIDのまま新着として扱う
  # (Mastodonが、届いた投稿にだけ override_timestamps を付けるのと同じ)
  attr_accessor :fetched
  # アカウントごと消すとき true(LocalAccountDeletionService)。投稿ごとの削除(Delete)は送らない
  attr_accessor :deleted_with_account
  # 保持期間を過ぎた他サーバの投稿を、こちらの保存分だけ消すとき true(RemoteStatusPurger)。投稿は相手のサーバに
  # 残っているので、返信先の返信数と相手の投稿数は減らさず、削除としても配らない
  attr_accessor :expiring_cached_copy

  # === バリデーション ===
  validates :ap_id, presence: true, uniqueness: true
  validates :object_type, presence: true, inclusion: { in: OBJECT_TYPES }
  validates :visibility, inclusion: { in: VISIBILITY_LEVELS }
  validates :published_at, presence: true
  validates :content, presence: true, if: :requires_content?
  # 本文の長さの上限は、自分の投稿にだけ当てる。他サーバの投稿は長さを確かめない(Mastodonと同じ)
  validates :content, length: { maximum: 10_000 }, if: :local?

  # === アソシエーション ===
  belongs_to :actor, inverse_of: :objects
  belongs_to :relay, optional: true
  has_many :activities, dependent: :destroy, foreign_key: :object_ap_id, primary_key: :ap_id, inverse_of: :object
  has_many :favourites, dependent: :destroy, foreign_key: :object_id, inverse_of: :object
  has_many :reblogs, dependent: :destroy, foreign_key: :object_id, inverse_of: :object
  has_many :media_attachments, dependent: :destroy, inverse_of: :object, foreign_key: :object_id, primary_key: :id
  has_many :object_tags, dependent: :destroy, foreign_key: :object_id, inverse_of: :object
  has_many :tags, through: :object_tags
  has_many :mentions, dependent: :destroy, foreign_key: :object_id, inverse_of: :object
  has_many :mentioned_actors, through: :mentions, source: :actor
  has_many :bookmarks, dependent: :destroy, foreign_key: :object_id, inverse_of: :object
  has_many :status_edits, dependent: :destroy, foreign_key: :object_id, inverse_of: :object
  has_many :quote_posts, dependent: :destroy, foreign_key: :object_id, inverse_of: :object
  has_many :quotes_of_this, class_name: 'QuotePost', dependent: :destroy, foreign_key: :quoted_object_id, inverse_of: :quoted_object
  has_one :poll, dependent: :destroy, foreign_key: :object_id, primary_key: :id, inverse_of: :object
  # pinned_statuses/filter_statusesはobjectsへのFKを持つため、宣言がないと
  # ピン留め・フィルタ対象の投稿削除がFOREIGN KEY constraint failedになる
  # （リモートのDelete activityが500を返し続け、再送ループを引き起こす）
  has_many :pinned_statuses, dependent: :delete_all, foreign_key: :object_id, inverse_of: :object
  has_many :filter_statuses, dependent: :delete_all, foreign_key: :status_id, inverse_of: :status

  # 会話（ダイレクトメッセージ用）
  belongs_to :conversation, optional: true

  # === スコープ ===
  scope :local, -> { where(local: true) }
  scope :remote, -> { where(local: false) }
  scope :public_posts, -> { where(visibility: 'public') }
  scope :unlisted, -> { where(visibility: 'unlisted') }
  scope :recent, -> { order(published_at: :desc) }
  scope :by_type, ->(type) { where(object_type: type) }
  scope :notes, -> { by_type('Note') }
  # 自分のサーバの投稿を数えるときの範囲。部分インデックス idx_objects_local_counts(local = 1 の行だけを持つ)を
  # 明示する。プランナに任せると object_type が先頭の索引を選び、他サーバの投稿まですべて読むことがある
  scope :local_for_counts, -> { local.from(Arel.sql('"objects" INDEXED BY "idx_objects_local_counts"')) }
  scope :articles, -> { by_type('Article') }
  scope :with_media, -> { joins(:media_attachments) }
  # 今も添付が載っている投稿(編集で添付をすべて外した投稿は、外した添付が付いたままなので除く)
  scope :with_current_media, lambda {
    joins(:media_attachments)
      .where("objects.ordered_media_attachment_ids IS NULL OR objects.ordered_media_attachment_ids != '[]'")
  }

  # 以下の絞り込みは条件をSQLの文字列で書く。固定投稿の一覧のように、ほかの表から投稿を結合した問い合わせにも
  # mergeで足せる(属性の条件 where(id: ...) をmergeすると、ページングのidなど同じ列のほかの条件と置き換わる)

  # with_current_mediaと同じ投稿を、添付を結合せずに選ぶ(添付がいくつあっても投稿は1行のまま)
  scope :with_attached_media, lambda {
    where(<<~SQL.squish)
      EXISTS (SELECT 1 FROM media_attachments WHERE media_attachments.object_id = objects.id)
      AND (objects.ordered_media_attachment_ids IS NULL OR objects.ordered_media_attachment_ids != '[]')
    SQL
  }
  # 返信でない投稿と、スレッドの続き(返信先の自分の投稿だけをさかのぼって、返信でない自分の投稿に行き着く返信)。
  # 他人への返信に自分で続けた返信と、さかのぼる途中で返信先が手元に無くなる返信は除く。
  # MastodonのStatus.without_replies(in_reply_to_account_idはStatus#carried_over_reply_to_account_idで引き継ぐ)と同じ
  scope :without_replies, lambda {
    where(<<~SQL.squish, depth_limit: SELF_THREAD_DEPTH_LIMIT)
      objects.in_reply_to_ap_id IS NULL OR EXISTS (
        WITH RECURSIVE ancestors(actor_id, in_reply_to_ap_id, depth) AS (
          SELECT parents.actor_id, parents.in_reply_to_ap_id, 1
          FROM objects parents WHERE parents.ap_id = objects.in_reply_to_ap_id
          UNION ALL
          SELECT parents.actor_id, parents.in_reply_to_ap_id, ancestors.depth + 1
          FROM objects parents JOIN ancestors ON parents.ap_id = ancestors.in_reply_to_ap_id
          WHERE ancestors.actor_id = objects.actor_id AND ancestors.depth < :depth_limit
        )
        SELECT 1 FROM ancestors
        WHERE ancestors.actor_id = objects.actor_id
          AND (ancestors.in_reply_to_ap_id IS NULL OR ancestors.depth >= :depth_limit)
      )
    SQL
  }
  # tag_idsのどれかのタグが付いた投稿(MastodonのStatus.tagged_withと同じ)
  scope :tagged_with, lambda { |tag_ids|
    where('objects.id IN (SELECT object_tags.object_id FROM object_tags WHERE object_tags.tag_id IN (?))', Array(tag_ids))
  }
  # tag_idsのタグがすべて付いた投稿(MastodonのStatus.tagged_with_allと同じ)
  scope :tagged_with_all, lambda { |tag_ids|
    Array(tag_ids).reduce(self) do |relation, tag_id|
      relation.where('EXISTS (SELECT 1 FROM object_tags WHERE object_tags.object_id = objects.id AND object_tags.tag_id = ?)', tag_id)
    end
  }
  # tag_idsのタグが1つも付いていない投稿(MastodonのStatus.tagged_with_noneと同じ)
  scope :tagged_with_none, lambda { |tag_ids|
    where('NOT EXISTS (SELECT 1 FROM object_tags WHERE object_tags.object_id = objects.id AND object_tags.tag_id IN (?))', Array(tag_ids))
  }

  # 会話関係
  scope :in_conversation, ->(conversation_id) { where(conversation_ap_id: conversation_id) }

  # 自分のサーバの投稿数(インスタンス情報・NodeInfo・管理画面の統計で使う)
  def self.local_status_count
    local_for_counts.notes.count
  end

  # アカウントの最終投稿日(last_status_at)に数える種類
  LAST_STATUS_TYPES = %w[Note Question].freeze

  # アカウントごとの最も新しい投稿の日時({ actor_id => 日時 })。投稿の無いアカウントは含めない。
  # アカウントと種類ごとに、GROUP BY の無い MAX を1つずつ引く。SQLiteはこの形のときだけ索引の端の1件を読んで
  # 終える(GROUP BY でまとめると、そのアカウントの投稿すべての索引の項目を読む)。
  # 索引 idx_objects_actor_type_published を名指ししているので、索引を消すときはここも直す
  def self.last_published_at_by_actor(actor_ids)
    ids = Array(actor_ids).compact.uniq
    return {} if ids.empty?

    latest = LAST_STATUS_TYPES.map do |type|
      Arel.sql('(SELECT MAX(published_at) FROM objects INDEXED BY idx_objects_actor_type_published ' \
               "WHERE objects.actor_id = actors.id AND objects.object_type = #{connection.quote(type)})")
    end
    time_type = type_for_attribute(:published_at)

    Actor.where(id: ids).pluck(:id, *latest).each_with_object({}) do |(actor_id, *values), result|
      newest = values.compact.max
      result[actor_id] = time_type.deserialize(newest) if newest
    end
  end

  # === コールバック ===
  before_validation :set_defaults, on: :create
  before_validation :generate_snowflake_id, on: :create
  before_save :extract_plaintext, if: :will_save_change_to_content?
  before_save :set_conversation_id
  around_create :retry_on_id_collision, if: :backdated_id?
  # 本文からメンション・タグを探してリンクにするのは、自分の投稿だけ。他サーバの投稿は本文を書き換えず、
  # メンション・タグは tag から記録する(RemoteMentionRecorder・RemoteHashtagRecorder)
  after_create :process_text_content, if: -> { local? && content.present? }
  # 返信先の返信数(Mastodonの Status#increment_counter_caches / decrement_counter_caches と同じ)
  after_create :increment_parent_replies_count, if: :counted_as_reply?
  after_update :process_text_content, if: -> { local? && saved_change_to_content? }
  # 削除を伝える宛先は、メンションが消える前に決める。has_manyのdependent: :destroyは宣言した時点で
  # before_destroyに登録されるので、prependでそれより先に走らせる
  before_destroy :capture_delete_inboxes, prepend: true, if: :deliver_deletion?
  after_destroy :create_delete_activity, if: :deliver_deletion?
  # 消えた投稿を指す通知(メンション・お気に入り・ブースト・引用・投票・編集など)を消す。中身の無い通知を
  # 返さない(Mastodonは通知を元の投稿と一緒に消す)
  after_destroy -> { Notification.remove_for_activity!('ActivityPubObject', id) }
  after_destroy :decrement_parent_replies_count, if: -> { counted_as_reply? && !expiring_cached_copy }
  # DMを消したら、会話の最後のメッセージを付け替え、メッセージが残らなければ会話を消す
  after_destroy :unlink_from_conversation, if: :conversation_id?
  after_save :create_activity_if_needed, if: :local?
  # トランザクション完了後に実行するコールバック（DBロック保持時間を最小化）
  after_commit :enqueue_pending_activity_delivery, on: :create, if: :local?
  after_commit :update_actor_posts_count, on: :create, if: -> { local? && %w[Note Question].include?(object_type) }
  after_commit :update_actor_posts_count_on_destroy, on: :destroy, if: -> { local? && %w[Note Question].include?(object_type) }
  # 他サーバのアカウントの投稿数は、相手のサーバから読んだ値を、届いた・消えた投稿の分だけ増減する
  # (Mastodonの Status#increment_counter_caches / decrement_counter_caches と同じく、DMは数えない)
  after_commit -> { adjust_remote_actor_posts_count(1) }, on: :create, if: :counted_remote_post?
  after_commit -> { adjust_remote_actor_posts_count(-1) }, on: :destroy, if: -> { counted_remote_post? && !expiring_cached_copy }
  # ストリーミングで配る(Streaming::Hub)
  after_commit :publish_creation_to_streaming, on: :create, if: -> { timeline_status? && within_realtime_window? }
  after_commit :publish_deletion_to_streaming, on: :destroy, if: -> { %w[Note Question].include?(object_type) && !expiring_cached_copy }
  # 投稿を消したら、ホームのエントリ(ブーストされた分も)を消す
  after_commit :remove_from_home_feed, on: :destroy

  # === URL生成メソッド ===
  def public_url
    ActivityPubContentProcessor.new(self).public_url
  end

  def activitypub_url
    ap_id
  end

  # === ActivityPub関連メソッド ===

  def local?
    local
  end

  def public?
    visibility == 'public'
  end

  # 認証なしで閲覧・取得させてよい投稿か(Webページ・埋め込み・ActivityPub取得・フィード)。
  # フォロワー限定(private)とDM(direct)は含めない
  def publicly_accessible?
    %w[public unlisted].include?(visibility)
  end

  def unlisted?
    visibility == 'unlisted'
  end

  def private?
    visibility == 'private'
  end

  def direct?
    visibility == 'direct'
  end

  # メンションされた相手か。読み込み済みのメンションがあれば、それを使う
  def mentioned?(viewer)
    return mentions.any? { |mention| mention.actor_id == viewer.id } if mentions.loaded?

    mentions.exists?(actor: viewer)
  end

  # viewerがこの投稿を見てよいか(viewerがnilなら未ログイン)。フォロワー限定の投稿は、
  # フォロワーのほか、メンションされた相手も見られる(MastodonのStatusPolicyと同じ)
  def visible_to?(viewer)
    return true if publicly_accessible?
    return false if viewer.nil?
    return true if actor_id == viewer.id

    case visibility
    when 'private' then viewer.follows.accepted.exists?(target_actor_id: actor_id) || mentioned?(viewer)
    when 'direct' then mentioned?(viewer)
    else false
    end
  end

  # ブーストできるのは公開・未収載の投稿と、自分のフォロワー限定の投稿だけ(Mastodonと同じ)。
  # 他人のフォロワー限定やDMをブーストすると、作者が選んだ範囲の外へ投稿を広げてしまう
  def boostable_by?(booster)
    publicly_accessible? || (visibility == 'private' && actor_id == booster.id)
  end

  def sensitive?
    sensitive
  end

  # === コンテンツ関連メソッド ===

  def note?
    object_type == 'Note'
  end

  def article?
    object_type == 'Article'
  end

  def media?
    ordered_media_attachments.any?
  end

  # 投稿に今載っている添付を、載せる順に返す(MastodonのStatus#ordered_media_attachmentsと同じ)。
  # 編集で外した添付は投稿に付いたまま残るので、表示や配送にはmedia_attachmentsではなくこちらを使う。
  # 順番の記録が無い投稿(他サーバの投稿など)は、付いている添付すべてをidの順に返す
  def ordered_media_attachments
    return media_attachments.sort_by(&:id) if ordered_media_attachment_ids.nil?

    by_id = media_attachments.index_by(&:id)
    ordered_media_attachment_ids.filter_map { |media_id| by_id[media_id.to_i] }
  end

  def reply?
    in_reply_to_ap_id.present?
  end

  def edited?
    edited_at.present?
  end

  def edits_count
    status_edits.count
  end

  # 会話のcontext(FEP-7888)で扱うスレッドの深さ。根へたどるのも(thread_root)、
  # 根から返信を集めるのも(ContextsController)、この段数まで
  THREAD_DEPTH_LIMIT = 10

  # thread_root で返信先を根の方へたどる再帰クエリ。THREAD_DEPTH_LIMIT 段までたどり、たどり着いたいちばん遠い投稿を返す
  # (返信先が循環していても、段数で止まる)
  THREAD_ROOT_SQL = <<~SQL.squish
    WITH RECURSIVE chain(id, in_reply_to_ap_id, depth) AS (
      SELECT id, in_reply_to_ap_id, 1 FROM objects WHERE ap_id = :parent
      UNION ALL
      SELECT objects.id, objects.in_reply_to_ap_id, chain.depth + 1
      FROM chain JOIN objects ON objects.ap_id = chain.in_reply_to_ap_id
      WHERE chain.depth < #{THREAD_DEPTH_LIMIT}
    )
    SELECT objects.* FROM chain JOIN objects ON objects.id = chain.id ORDER BY chain.depth DESC LIMIT 1
  SQL

  # 会話スレッドのルート投稿(ローカルDBで辿れる範囲で、10段まで)。FEP-7888のcontext算出に使う。
  # 返信先は1回の問い合わせでたどる
  def thread_root
    return self if in_reply_to_ap_id.blank?

    ActivityPubObject.find_by_sql([THREAD_ROOT_SQL, { parent: in_reply_to_ap_id }]).first || self
  end

  # FEP-7888: この投稿が属する会話のcontext URI。
  # ルートがローカルなら自前のコレクションURL、リモートならルートが宣言したcontextを継承。
  # 辿り着いたローカルの投稿がまだ返信なら(返信先が手元に無いなど)、会話の始まりが分からないので出さない。
  # 自分の投稿を始まりとする別の会話として宣言すると、contextで会話をまとめる実装では別のスレッドになる
  def fep7888_context_uri
    root = thread_root
    if root.local?
      return nil if root.reply?

      return "#{Rails.application.config.activitypub.base_url}/contexts/#{root.id}"
    end

    ctx = begin
      JSON.parse(root.raw_data || '{}')['context']
    rescue JSON::ParserError
      nil
    end
    ctx.is_a?(String) && ctx.start_with?('http') ? ctx : nil
  end

  def quotes_count
    quotes_of_this.count
  end

  def quoted?
    quote_posts.any?
  end

  # 内容は変えずに最新の状態をUpdateとして配送し直す(引用の承認が届いたときなど)
  def redistribute!
    create_update_activity if local?
  end

  # 投票の今の集計を、投稿を届けた相手と、投票した人のサーバへUpdateで配る
  # (Mastodonの ActivityPub::DistributePollUpdateWorker と同じ)
  def distribute_poll_update!
    return unless local? && poll

    inboxes = distribution_inboxes.concat(Actor.delivery_inboxes(poll.voters)).uniq
    transaction { enqueue_send_activity(build_update_activity, inboxes) }
  end

  def root_conversation
    return self unless reply?

    current = self
    current = current.in_reply_to while current.in_reply_to.present?
    current
  end

  # 会話を表す値。conversation_ap_id が空の投稿では、保存時に付ける値(set_conversation_id)と同じ求め方をする
  def conversation_key
    conversation_ap_id.presence || in_reply_to_ap_id.presence || ap_id
  end

  def conversation_thread
    return ActivityPubObject.where(id: id) if conversation_ap_id.blank?

    ActivityPubObject.in_conversation(conversation_ap_id).recent
  end

  # === ActivityPub JSON-LD出力 ===

  def to_activitypub
    ActivityPubObjectSerializer.new(self).to_activitypub
  end

  # === 表示用メソッド ===

  def display_content
    ActivityPubContentProcessor.new(self).display_content
  end

  def truncated_content(length = 500)
    return '' if content_plaintext.blank?

    if content_plaintext.length > length
      "#{content_plaintext[0, length]}..."
    else
      content_plaintext
    end
  end

  def formatted_content
    return '' if content.blank?

    # HTMLサニタイズ済みコンテンツとして扱う
    ActionController::Base.helpers.sanitize(content, tags: %w[p br strong em a],
                                                     attributes: %w[href])
  end

  def build_activitypub_content
    return content if content.blank?

    # 既存のTextLinkingHelperを使ってURLとメンションをリンク化
    auto_link_urls(content)
  end

  # ピン留めとしてだけ取り込んでいた投稿を、通常の投稿にする(作者本人からCreateが届いたとき)。
  # タイムラインに載る投稿になるので、作成のときと同じくストリーミングで配る
  def promote_from_pinned_only!
    return unless is_pinned_only

    update!(is_pinned_only: false)
    publish_creation_to_streaming if timeline_status?
  end

  # 編集前のスナップショットを作成
  def create_edit_snapshot!
    StatusEdit.create_snapshot(self)
  end

  # 編集を実行する。編集前の記録・添付・投票・本文の変更とUpdateの記録を1つのトランザクションで確定し、
  # 途中で失敗したら何も残さない(MastodonのUpdateStatusServiceと同じ)。
  # 相手サーバへの配送とストリーミングは、確定してから行う
  def perform_edit!(params)
    mentioned_before = mentions.pluck(:actor_id)
    retries = 0
    begin
      update_activity = nil
      edited = transaction do
        update_activity = apply_edit(params)
        true
      end
    rescue ActiveRecord::StatementInvalid => e
      raise unless e.message.include?('database is locked') && retries < EDIT_LOCK_RETRIES

      # 巻き戻した後のメモリ上の状態を捨ててからやり直す
      retries += 1
      reload
      sleep(0.5 * retries)
      retry
    end
    return false unless edited

    deliver_edit(update_activity, mentioned_before) if update_activity
    StreamingEvent.publish_status_update(self)

    true
  end

  # 投票の編集。選択肢と複数選択が変わらなければ、票はそのまま残す(Mastodonと同じ)。
  # 変わったときは、これまでの票は別の問いへの票になるので消す。投票が送られなければ投票を外す。
  # 足す投票が作れない(選択肢の数か締切が範囲の外)ときは、編集を断る
  # (Mastodonの UpdateStatusService#update_poll! も、投票を保存できなければ422)
  def update_poll_for_edit(poll_param)
    if poll_param.blank?
      poll&.destroy
    elsif poll.blank?
      reject_edit('Poll is invalid') unless PollCreationService.create_for_status(self, poll_param)
    else
      update_existing_poll_for_edit(poll_param)
    end
  end

  def update_existing_poll_for_edit(poll_param)
    titles = poll_param[:options].map(&:to_s)
    multiple = poll_param[:multiple] || false

    if poll.option_titles != titles || poll.multiple != multiple
      # 票を先に消してから保存する(保存のときに票から数え直すため)
      poll.poll_votes.delete_all
      poll.options = titles.map { |title| { 'title' => title } }
    end
    poll.multiple = multiple
    poll.hide_totals = poll_param[:hide_totals] || false
    poll.save!
  end

  private

  # === 編集 ===

  # 編集の中身。検証で失敗したらerrorsに理由を残して巻き戻す。成功したら配送するUpdateの記録を返す
  def apply_edit(params)
    # 編集前の状態を保存
    create_edit_snapshot!

    # 添付と投票を先に変える(添付をすべて外した本文なしの編集を、本文の検証で止めるため)
    update_media_for_edit(params) if params.key?(:media_ids)
    update_poll_for_edit(params[:poll]) if params.key?(:poll)

    raise ActiveRecord::Rollback unless update(edit_attributes(params))

    build_update_activity if local?
  end

  def edit_attributes(params)
    attributes = {}
    # 本文はクライアントが書いた文(プレーンテキスト)。保存してある本文(リンクにしたHTML)と同じなら、
    # 変わらないので入れ直さない
    if params.key?(:content) && params[:content] != content
      attributes[:content] = params[:content]
      attributes[:content_from_client] = true
    end
    attributes[:summary] = params[:summary] if params.key?(:summary)
    # 閲覧注意かCW(summary)が送られたときは、閲覧注意の指定があるか、CWが付いていれば閲覧注意にする
    # (MastodonのUpdateStatusServiceと同じ)
    if params.key?(:sensitive) || params.key?(:summary)
      attributes[:sensitive] = ActiveModel::Type::Boolean.new.cast(params[:sensitive]) || params[:summary].present?
    end
    # 言語が送られなければ、今の言語のまま(Mastodonと同じ)
    attributes[:language] = params[:language] if params[:language].present?
    attributes[:quote_policy] = params[:quote_policy] if params.key?(:quote_policy)
    attributes[:edited_at] = Time.current
    attributes
  end

  # 添付の編集(MastodonのUpdateStatusService#update_media_attachments!と同じ)。
  # 載せる添付と順番はordered_media_attachment_idsに記録する。外した添付は投稿に付けたまま残し、
  # レコードもファイルも消さない(編集履歴が引くため。投稿を消すと、ほかの添付と同じ扱いになる)
  def update_media_for_edit(params)
    requested_ids = Array(params[:media_ids]).map(&:to_i).uniq
    requested = editable_media_for(requested_ids)

    apply_media_attributes(requested, params[:media_attributes])

    added_ids = requested.select { |media| media.object_id.nil? }.map(&:id)
    MediaAttachment.where(id: added_ids).update_all(object_id: id) if added_ids.any?

    self.ordered_media_attachment_ids = requested_ids
    media_attachments.reset
  end

  # 編集で載せられるのは、この投稿に付いている添付か、まだどの投稿にも付いていない自分の添付だけ。
  # 見つからないもの・処理が終わっていないものがあれば編集を断る(Mastodonのvalidate_media!と同じ)
  def editable_media_for(requested_ids)
    return [] if requested_ids.empty?

    found = actor.media_attachments.where(id: requested_ids, object_id: [nil, id]).to_a
    missing_ids = requested_ids - found.map(&:id)
    reject_edit("Media not found: #{missing_ids.join(', ')}") if missing_ids.any?
    reject_edit('Cannot attach files that have not finished processing') unless found.all?(&:processed?)

    found
  end

  # 載せる添付の代替テキストと注目点を変える(Mastodonのmedia_attributesと同じ)
  def apply_media_attributes(requested, media_attributes)
    Array(media_attributes).each do |attributes|
      media = requested.find { |attachment| attachment.id == attributes[:id].to_i }
      next if media.nil?

      media.description = attributes[:description] if attributes.key?(:description)
      media.focus = attributes[:focus] if attributes.key?(:focus)
      media.save!
    end
  rescue ActiveRecord::RecordInvalid => e
    reject_edit(e.record.errors.full_messages.to_sentence)
  end

  def reject_edit(message)
    errors.add(:base, message)
    raise ActiveRecord::Rollback
  end

  # === ストリーミング ===

  # 公開・ハッシュタグ・リストのタイムラインに載りうる投稿か
  def timeline_status?
    %w[Note Question].include?(object_type) && !is_pinned_only && visibility != 'direct'
  end

  # 取得して取り込んだ古い投稿は、新着として配らない(Mastodonの within_realtime_window? と同じ)
  def within_realtime_window?
    !fetched || published_at.nil? || published_at >= REALTIME_WINDOW.ago
  end

  # 取得して取り込む他サーバの投稿で、投稿日時が過去のものは、IDを投稿日時から作る
  # (Mastodonの Snowflake::Callbacks と同じ)
  def backdated_id?
    fetched && !local? && published_at.present? && published_at < Time.current
  end

  def new_snowflake_id
    backdated_id? ? Letter::Snowflake.generate_backdated(published_at) : super
  end

  # 同じ時刻の投稿とIDが重なったら、IDを作り直して保存し直す(Mastodonの Snowflake::Callbacks と同じ)
  def retry_on_id_collision
    tries = 0
    begin
      yield
    rescue ActiveRecord::RecordNotUnique => e
      raise if tries >= ID_COLLISION_RETRIES || e.message.exclude?('objects.id')

      tries += 1
      self.id = new_snowflake_id
      retry
    end
  end

  def publish_creation_to_streaming
    StreamingEvent.publish_status(self)
  end

  def publish_deletion_to_streaming
    StreamingEvent.publish_delete(id, public_visibility: visibility == 'public')
  end

  def remove_from_home_feed
    HomeFeedManager.remove_by_object(id)
  end

  def unlink_from_conversation
    Conversation.find_by(id: conversation_id)&.remove_status!(self)
  end

  # === ActivityPub ヘルパーメソッド ===

  def build_audience_list(type)
    ActivityBuilders::AudienceBuilder.new(self).build(type)
  end

  def build_attachment_list
    ActivityBuilders::AttachmentBuilder.new(self).build
  end

  def build_tag_list
    ActivityBuilders::TagBuilder.new(self).build
  end

  # === バリデーション・コールバックヘルパー ===

  def set_defaults
    set_timestamps
    set_local_flag
    set_visibility_and_language
    set_sensitivity
    set_ap_id_for_local
  end

  def set_timestamps
    self.published_at ||= Time.current
  end

  def set_local_flag
    self.local = actor&.local? if local.nil?
  end

  def set_visibility_and_language
    self.visibility ||= 'public'
    # 言語を補うのは自分の投稿だけ。他サーバの投稿は、文書(contentMapなど)に書かれた言語だけを使い、
    # 書かれていなければ空のままにする(Mastodonと同じ)
    self.language = default_language if local? && language.blank?
  end

  # 自分の投稿の既定の言語。ユーザの設定(posting:default:language)を使い、無ければサーバの既定のロケール
  def default_language
    actor&.setting('posting:default:language').presence || Rails.application.config.activitypub.default_locale
  end

  def set_sensitivity
    # CW(summary)を付けた自分の投稿は、閲覧注意にする(MastodonのPostStatusServiceと同じ)。
    # 他サーバの投稿は、受け取った値のまま
    self.sensitive = true if local? && summary.present?
    self.sensitive = false if sensitive.nil?
  end

  def set_ap_id_for_local
    return unless local? && ap_id.blank?

    # Snowflake IDが生成されていない場合は生成
    generate_snowflake_id if id.blank?

    self.ap_id = generate_ap_id
  end

  def generate_ap_id
    return unless local?

    "#{base_url}/users/#{actor.username}/posts/#{id}"
  end

  def base_url
    Rails.application.config.activitypub.base_url
  end

  # 検索・ActivityPubの source・ページの説明に使う本文の文字列。本文が変わったときだけ作り直す。
  # クライアントが書いた文は、書かれたまま(< や > も文字のまま)。HTMLの本文は、段落の境と改行を残し、
  # 実体参照を文字に戻す(ActivityPub::HtmlStripper)
  def extract_plaintext
    self.content_plaintext = if content.blank?
                               nil
                             elsif content_from_client
                               content.to_s.strip
                             else
                               ActivityPub::HtmlStripper.strip(content)
                             end
  end

  def set_conversation_id
    if reply? && conversation_ap_id.blank?
      set_reply_conversation_id
    elsif conversation_ap_id.blank?
      set_new_conversation_id
    end
  end

  def set_reply_conversation_id
    parent = ActivityPubObject.find_by(ap_id: in_reply_to_ap_id)
    self.conversation_ap_id = parent&.conversation_ap_id || in_reply_to_ap_id
  end

  def set_new_conversation_id
    self.conversation_ap_id = ap_id
  end

  def requires_content?
    return false if ordered_media_attachments.any?
    return false if raw_data_has_attachments?

    # Vote、Question、メディア付きオブジェクトはcontentが不要
    %w[Note Article].include?(object_type)
  end

  def raw_data_has_attachments?
    return false if raw_data.blank?

    data = JSON.parse(raw_data)
    # 添付は、1つだけなら配列でないことがある
    Array.wrap(data['attachment']).any?
  rescue JSON::ParserError
    false
  end

  def create_activity_if_needed
    return unless saved_change_to_id? # 新規作成時のみ実行

    existing_activity = Activity.find_by(object_ap_id: ap_id, activity_type: 'Create')
    if existing_activity
      @pending_create_activity = existing_activity
      return existing_activity
    end

    activity = Activity.create!(
      ap_id: "#{ap_id}#create",
      activity_type: 'Create',
      actor: actor,
      object_ap_id: ap_id,
      published_at: published_at,
      local: true
    )

    # ジョブ登録はafter_commitで行う（トランザクション完了後）
    @pending_create_activity = activity
    activity
  end

  def enqueue_pending_activity_delivery
    return unless @pending_create_activity

    queue_activity_delivery(@pending_create_activity)
    @pending_create_activity = nil
  end

  # 消したことを、投稿を届けた相手に伝えるか。アカウントごと消すとき(アカウントの関連として消すときを含む)は、
  # 投稿ごとには伝えず、アカウントの削除を1回だけ送る(MastodonのDeleteAccountServiceと同じ)
  def deliver_deletion?
    local? && !deleted_with_account && !destroyed_by_association
  end

  def capture_delete_inboxes
    @delete_inboxes = distribution_inboxes(unsafe: true)
  end

  # 投稿を届けた相手と、投稿に反応した相手には削除も届ける(Mastodonと同じ)。届かなければ相手のサーバに投稿が残る
  def create_delete_activity
    activity = Activity.create!(
      ap_id: ApIdGeneration.generate_ap_id,
      activity_type: 'Delete',
      actor: actor,
      target_ap_id: ap_id,
      published_at: Time.current,
      local: true,
      processed: true
    )

    enqueue_send_activity(activity, @delete_inboxes)
  end

  def process_text_content
    ActivityPubContentProcessor.new(self).process_text_content
  end

  def update_actor_posts_count
    actor.presence&.update_posts_count!
  rescue StandardError => e
    Rails.logger.error "Failed to update actor posts count: #{e.message}"
  end

  alias update_actor_posts_count_on_destroy update_actor_posts_count

  # 返信数に数えるのは、公開・未収載の返信だけ(Mastodonの Status#distributable? と同じ)。
  # フォロワー限定やDMの返信は、返信先の返信数から存在が分かってしまうので数えない
  def counted_as_reply?
    reply? && publicly_accessible?
  end

  def increment_parent_replies_count
    ActivityPubObject.where(ap_id: in_reply_to_ap_id).update_counters(replies_count: 1)
  end

  def decrement_parent_replies_count
    ActivityPubObject.where(ap_id: in_reply_to_ap_id).where('replies_count > 0')
                     .update_all('replies_count = replies_count - 1')
  end

  # ピン留めの表示のためだけに取り込んだ投稿は、相手のサーバから読んだ投稿数にすでに含まれている
  def counted_remote_post?
    !local? && %w[Note Question].include?(object_type) && !is_pinned_only && visibility != 'direct'
  end

  def adjust_remote_actor_posts_count(delta)
    actor.presence&.adjust_remote_count!(:posts_count, delta)
  rescue StandardError => e
    Rails.logger.error "Failed to adjust actor posts count: #{e.message}"
  end

  # Updateの記録を作って配送する
  def create_update_activity
    queue_activity_delivery(build_update_activity)
  end

  # 編集を伝えるUpdateの記録を作る。配送は呼び出し側がトランザクションの確定後に行う
  def build_update_activity
    Activity.create!(
      ap_id: "#{ap_id}#update-#{Time.current.to_f}",
      activity_type: 'Update',
      actor: actor,
      object_ap_id: ap_id,
      published_at: Time.current,
      local: true
    )
  end

  # ActivityPub配信をキューする
  def queue_activity_delivery(activity)
    enqueue_send_activity(activity, distribution_inboxes)
  end

  # 編集を伝えるUpdateを配送する。編集で本文から外したメンションの相手にも、公開・未収載の投稿なら
  # この編集のUpdateだけは届ける(StatusReachFinder)
  def deliver_edit(activity, mentioned_before)
    unmentioned_actor_ids = unmentioned_reachable_actor_ids(mentioned_before - mentions.pluck(:actor_id))
    enqueue_send_activity(activity, StatusReachFinder.new(self, unmentioned_actor_ids: unmentioned_actor_ids).inboxes)
  end

  # 外したメンションの相手のうち、Updateを届けてよい相手。ブロックした相手とドメインブロックしたサーバの相手は除く
  # (MastodonのProcessMentionsServiceは、ブロックした相手へのメンションを消し、その相手には届けない)
  def unmentioned_reachable_actor_ids(actor_ids)
    return [] if actor_ids.empty?

    Actor.where(id: actor_ids).reject { |target| actor.blocking?(target) || actor.domain_blocking?(target.domain) }.map(&:id)
  end

  # 投稿の活動(Create/Update/Delete)を届ける宛先
  def distribution_inboxes(unsafe: false)
    StatusReachFinder.new(self, unsafe: unsafe).inboxes
  end
end
