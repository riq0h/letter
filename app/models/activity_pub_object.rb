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

  # 保存するときに本文から見つけたメンションで、通知を作らないとき true(古い投稿を取得して取り込んだときなど)
  attr_accessor :skip_mention_notifications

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
  scope :articles, -> { by_type('Article') }
  scope :with_media, -> { joins(:media_attachments) }
  scope :without_replies, -> { where(in_reply_to_ap_id: nil) }

  # 会話関係
  scope :in_conversation, ->(conversation_id) { where(conversation_ap_id: conversation_id) }

  # === コールバック ===
  before_validation :set_defaults, on: :create
  before_validation :generate_snowflake_id, on: :create
  before_save :extract_plaintext
  before_save :set_conversation_id
  after_create :process_text_content, if: -> { content.present? }
  after_update :process_text_content, if: -> { local? && saved_change_to_content? }
  # 削除を伝える宛先は、メンションが消える前に決める。has_manyのdependent: :destroyは宣言した時点で
  # before_destroyに登録されるので、prependでそれより先に走らせる
  before_destroy :capture_delete_inboxes, prepend: true, if: :local?
  after_destroy :create_delete_activity, if: :local?
  after_save :create_activity_if_needed, if: :local?
  # トランザクション完了後に実行するコールバック（DBロック保持時間を最小化）
  after_commit :enqueue_pending_activity_delivery, on: :create, if: :local?
  after_commit :update_actor_posts_count, on: :create, if: -> { local? && object_type == 'Note' }
  after_commit :update_actor_posts_count_on_destroy, on: :destroy, if: -> { local? && object_type == 'Note' }
  # ストリーミングで配る(Streaming::Hub)
  after_commit :publish_creation_to_streaming, on: :create, if: :timeline_status?
  after_commit :publish_deletion_to_streaming, on: :destroy, if: -> { %w[Note Question].include?(object_type) }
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
    media_attachments.any?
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

  # 会話スレッドのルート投稿(ローカルDBで辿れる範囲)。FEP-7888のcontext算出に使う
  def thread_root
    current = self
    10.times do
      break if current.in_reply_to_ap_id.blank?

      parent = ActivityPubObject.find_by(ap_id: current.in_reply_to_ap_id)
      break unless parent

      current = parent
    end
    current
  end

  # FEP-7888: この投稿が属する会話のcontext URI。
  # ルートがローカルなら自前のコレクションURL、リモートならルートが宣言したcontextを継承
  def fep7888_context_uri
    root = thread_root
    return "#{Rails.application.config.activitypub.base_url}/contexts/#{root.id}" if root.local?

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

  def root_conversation
    return self unless reply?

    current = self
    current = current.in_reply_to while current.in_reply_to.present?
    current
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

  # 編集前のスナップショットを作成
  def create_edit_snapshot!
    StatusEdit.create_snapshot(self)
  end

  # 編集を実行
  def perform_edit!(params)
    # 編集前の状態を保存
    create_edit_snapshot!

    update_attributes = {}
    update_attributes[:content] = params[:content] if params.key?(:content)
    update_attributes[:summary] = params[:summary] if params.key?(:summary)
    # 閲覧注意かCW(summary)が送られたときは、閲覧注意の指定があるか、CWが付いていれば閲覧注意にする
    # (MastodonのUpdateStatusServiceと同じ)
    if params.key?(:sensitive) || params.key?(:summary)
      update_attributes[:sensitive] = ActiveModel::Type::Boolean.new.cast(params[:sensitive]) || params[:summary].present?
    end
    # 言語が送られなければ、今の言語のまま(Mastodonと同じ)
    update_attributes[:language] = params[:language] if params[:language].present?
    update_attributes[:quote_policy] = params[:quote_policy] if params.key?(:quote_policy)
    update_attributes[:edited_at] = Time.current

    return false unless update(update_attributes)

    # メディア添付の更新
    if params.key?(:media_ids)
      if params[:media_ids].present? && params[:media_ids].any?
        # 既存のメディアと新しいメディアの両方を考慮
        existing_media = media_attachments.where(id: params[:media_ids])
        new_media = actor.media_attachments.where(id: params[:media_ids], object_id: nil)
        all_requested_media = (existing_media + new_media).uniq

        self.media_attachments = all_requested_media
      else
        # メディアIDが空の場合は関連付けを解除（レコードは保持）
        current_media = media_attachments.to_a
        current_media.each { |media| media.update!(object_id: nil) }
        association(:media_attachments).reset
      end
    end

    # 投票の更新処理
    update_poll_for_edit(params[:poll]) if params.key?(:poll)

    # ActivityPub配信用のUpdate活動を作成
    create_update_activity if local?

    # 添付や投票も含めて編集し終えてから配る
    StreamingEvent.publish_status_update(self)

    true
  end

  # 投票の編集。選択肢と複数選択が変わらなければ、票はそのまま残す(Mastodonと同じ)。
  # 変わったときは、これまでの票は別の問いへの票になるので消す。投票が送られなければ投票を外す
  def update_poll_for_edit(poll_param)
    if poll_param.blank?
      poll&.destroy
    elsif poll.blank?
      PollCreationService.create_for_status(self, poll_param)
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

  # === ストリーミング ===

  # 公開・ハッシュタグ・リストのタイムラインに載りうる投稿か
  def timeline_status?
    %w[Note Question].include?(object_type) && !is_pinned_only && visibility != 'direct'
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

  def extract_plaintext
    return if content.blank?

    # HTMLタグを除去してプレーンテキストを抽出
    self.content_plaintext = ActionController::Base.helpers.strip_tags(content)
                                                   .gsub(/\s+/, ' ')
                                                   .strip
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
    return false if media_attachments.any?
    return false if raw_data_has_attachments?

    # Vote、Question、メディア付きオブジェクトはcontentが不要
    %w[Note Article].include?(object_type)
  end

  def raw_data_has_attachments?
    return false if raw_data.blank?

    data = JSON.parse(raw_data)
    attachments = data['attachment']
    attachments.is_a?(Array) && attachments.any?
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

  def capture_delete_inboxes
    @delete_inboxes = distribution_inboxes
  end

  # 投稿を届けた相手には削除も届ける(Mastodonと同じ)。届かなければ相手のサーバに投稿が残る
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

  # Update活動を作成してActivityPub配信
  def create_update_activity
    activity = Activity.create!(
      ap_id: "#{ap_id}#update-#{Time.current.to_f}",
      activity_type: 'Update',
      actor: actor,
      object_ap_id: ap_id,
      published_at: Time.current,
      local: true
    )

    # ActivityPub配信をキューに追加
    queue_activity_delivery(activity)
  end

  # ActivityPub配信をキューする
  def queue_activity_delivery(activity)
    enqueue_send_activity(activity, distribution_inboxes)
  end

  # 投稿の活動(Create/Update/Delete)を届ける宛先
  def distribution_inboxes
    # メンションされたアクター(外部)のinboxは、公開範囲によらず配信対象
    inboxes = mentioned_actors.where(local: false).pluck(:inbox_url)

    # DMはメンションされたアクターだけ。それ以外はフォロワーにも届ける。
    # フォロワーへは共有inboxを優先(同じサーバのフォロワーへの重複配送を避ける)
    inboxes.concat(Actor.delivery_inboxes(actor.followers)) unless visibility == 'direct'

    # 公開の投稿は購読しているリレーにも送る。Mastodonと同じく投稿の活動そのものを送り、
    # リレーがほかの購読者へ中継する
    inboxes.concat(Relay.enabled.pluck(:inbox_url)) if visibility == 'public'

    inboxes.uniq.compact
  end
end
