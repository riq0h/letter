# frozen_string_literal: true

class Poll < ApplicationRecord
  # 他サーバの投票を、表示したときに取り直すまでに空ける時間。Mastodonは1分(Poll::MAKE_FETCH_HAPPEN)。その2倍
  REFRESH_INTERVAL = 2.minutes
  # 締め切った他サーバの投票を取り直しても、最終の票数を反映できなかったとき(相手のサーバが応答しない・
  # 投稿が消えたなど)に、次に取り直すまで空ける時間。投稿を表示するたびに取りに行かないようにする。
  # Mastodonは投稿の表示では取り直さず、取れなかったときに間を空ける仕組みも無いので、当たる値は無い
  # (相手のサーバから数を取れなかったときの RemoteActorCountsFetcher::RETRY_INTERVAL と同じ)
  RETRY_INTERVAL_AFTER_END = 1.hour

  # 他サーバの投票から取り込む選択肢の数の上限。超えた分は捨て、投票は取り込む。
  # Mastodonは500(ActivityPub::Parser::PollParser::MAX_ITEMS)。その2倍
  MAX_REMOTE_OPTIONS = 1_000

  # 自分の投票の選択肢の数と長さ、締切までの長さ。投票の作成・検証と instance API の値はこれを使う
  # (Mastodonの PollOptionsValidator・PollExpirationValidator と同じ値)
  MAX_OPTIONS = 4
  MAX_OPTION_CHARS = 50
  MIN_EXPIRATION = 5.minutes
  MAX_EXPIRATION = 1.month

  belongs_to :object, class_name: 'ActivityPubObject', primary_key: :id
  has_many :poll_votes, dependent: :destroy
  has_many :voters, through: :poll_votes, source: :actor

  # 締切が要るのは自分の投票だけ。他サーバの投票は、締切のないものも受け取る(Mastodonと同じ)
  validates :expires_at, presence: true, unless: :remote_poll?
  validates :options, presence: true
  validate :validate_options_format
  validate :validate_expiry_time, on: :create
  validate :validate_not_expired_on_create, on: :create

  scope :expired, -> { where(expires_at: ...Time.current) }
  scope :active, -> { where(expires_at: nil).or(where(expires_at: Time.current..)) }

  before_save :calculate_vote_counts

  # 他サーバの Question の選択肢(oneOf か anyOf の項目)を、題名と票数の組にして文書の順に上限の数まで返す。
  # 題名は name を読み、無ければ content を読む(Mastodonの ActivityPub::Parser::PollParser#options と同じ)。
  # 題名の無い項目と、選択肢の形(Hash)でない項目は除き、票数が整数でなければ0にする。
  # 取り込むときも、票数の更新を受けたときも使う
  def self.options_from_activitypub(object_data)
    items = object_data['oneOf'] || object_data['anyOf']
    Array.wrap(items).grep(Hash).first(MAX_REMOTE_OPTIONS).filter_map do |item|
      title = [item['name'], item['content']].find { |text| text.is_a?(String) && text.present? }
      next unless title

      votes = item['replies'].is_a?(Hash) ? item['replies']['totalItems'] : nil
      { 'title' => title, 'votes_count' => votes.is_a?(Integer) ? votes : 0 }
    end
  end

  # 他サーバの Question から締切を読む(Mastodonの ActivityPub::Parser::PollParser#expires_at と同じ)。
  # closed が日時ならその日時、日時でない closed(true など)なら今、どちらも無ければ endTime。
  # どれも無い(または日時として読めない)ときは nil で、締切のない投票になる
  def self.expiry_from_activitypub(object_data)
    closed = object_data['closed']
    if closed.is_a?(String)
      Time.zone.parse(closed)
    elsif !closed.nil? && closed != false
      Time.current
    elsif object_data['endTime'].is_a?(String)
      Time.zone.parse(object_data['endTime'])
    end
  rescue ArgumentError
    nil
  end

  # 締切のない投票(expires_at が nil)は、締め切られない
  def expired?
    expires_at.present? && expires_at < Time.current
  end

  def active?
    !expired?
  end

  def option_titles
    return [] unless options.is_a?(Array)

    options.filter_map { |option| option['title'] || option[:title] }
  end

  def option_votes_count(index)
    return 0 unless options.is_a?(Array) && index < options.length

    if remote_poll?
      options[index]['votes_count'] || 0
    else
      poll_votes.where(choice: index).count
    end
  end

  def remote_poll?
    object&.actor && !object.actor.local?
  end

  def vote_for!(actor, choices)
    return false if expired?
    # 作者は自分の投票に票を入れられない(Mastodonの VoteValidator#self_vote? と同じ)
    return false if authored_by?(actor)

    choices = Array(choices).uniq
    return false if choices.empty?
    return false if !multiple && choices.length > 1
    return false if choices.any? { |choice| choice.negative? || choice >= options.length }
    return false if already_voted?(actor, choices)

    ActiveRecord::Base.transaction do
      first_vote = !voted_by?(actor)
      choices.each do |choice|
        poll_votes.create!(actor: actor, choice: choice)
      end

      count_own_votes_until_tallied(choices, first_vote) if remote_poll?
      calculate_vote_counts
      save!
    end

    true
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    false
  end

  # 投票し直しはできない。複数選択の投票では、まだ選んでいない選択肢だけを足せる(Mastodonと同じ)。
  # 他サーバの投票では、相手へ送った票は取り消せないので、し直しを認めると集計が合わなくなる
  def already_voted?(actor, choices)
    votes = poll_votes.where(actor: actor)
    multiple ? votes.exists?(choice: choices) : votes.exists?
  end

  def voted_by?(actor)
    poll_votes.exists?(actor: actor)
  end

  def authored_by?(actor)
    actor.present? && object&.actor_id == actor.id
  end

  # 各選択肢の票数を見せてよいか。集計を隠す投票は、締め切るまで誰にも見せない(作者にも。Mastodonの
  # Poll#show_totals_now? と同じ)
  def show_totals_now?
    expired? || !hide_totals
  end

  def actor_choices(actor)
    poll_votes.where(actor: actor).pluck(:choice)
  end

  def to_mastodon_api
    {
      id: id.to_s,
      expires_at: expires_at&.iso8601,
      expired: expired?,
      multiple: multiple,
      votes_count: total_votes_count,
      voters_count: total_voters_count,
      options: serialize_options,
      emojis: [],
      voted: false, # 現在のユーザに基づいてコントローラーで設定される
      own_votes: [] # 現在のユーザに基づいてコントローラーで設定される
    }
  end

  # 自分の投票に票が入ったら、新しい集計を少し後にまとめて配る。集計を隠す投票は、締め切るまで配らない
  # (Mastodonの VoteService#distribute_poll! と同じ)
  def distribute_tallies_later
    return if remote_poll? || hide_totals

    DistributePollUpdateJob.perform_debounced(object_id)
  end

  # 他サーバの投票に票を入れたら、締め切った後に集計を取り直して投票した人へ知らせる確認を予約する
  # (Mastodonの VoteService#queue_final_poll_check! と同じく、締切の5分後)。投票していない他サーバの投票には予約しない
  def schedule_final_check
    return unless remote_poll? && expires_at

    PollExpirationNotifyJob.set(wait_until: expires_at + 5.minutes).perform_later(id)
  end

  # 取り直したほうがよい他サーバの投票か(Mastodonの Poll#possibly_stale? と同じ条件)。最後に受け取った・
  # 取得したのが締切より前(締切の無い投票なら、いつでも)で、そこから REFRESH_INTERVAL 以上たったもの。
  # その時刻の記録が無い投票も含む
  def possibly_stale?
    remote_poll? && last_fetched_before_expiration? && time_passed_since_last_fetch?
  end

  # 取り直したほうがよい他サーバの投票なら、元のサーバから取り直すジョブを積む(Mastodonの
  # Api::V1::PollsController#refresh_poll と同じ条件。Mastodonはその場で取りに行くが、ここでは表示を待たせない)。
  # 同じ投票には、REFRESH_INTERVAL のあいだに1回だけ積む(defer_refresh で延ばしたときは、そのあいだ積まない)。
  # on_behalf_of: 表示したこのサーバのアカウント
  def refresh_later(on_behalf_of = nil)
    return false unless possibly_stale?
    return false unless Rails.cache.write(refresh_key, true, expires_in: REFRESH_INTERVAL, unless_exist: true)

    RefreshRemotePollJob.perform_later(id, on_behalf_of&.id)
    true
  rescue StandardError => e
    # 積めなくても表示は続ける。次に表示したときに積めるよう、印を消す
    Rails.logger.error "Failed to enqueue a refresh of poll #{id}: #{e.message}"
    Rails.cache.delete(refresh_key)
    false
  end

  # 次の取り直しを、period のあいだ積まないようにする(取り直しても反映できなかったときに使う)
  def defer_refresh(period)
    Rails.cache.write(refresh_key, true, expires_in: period)
  end

  def total_votes_count
    if remote_poll?
      options&.sum { |o| o['votes_count'] || 0 } || 0
    else
      votes_count
    end
  end

  def total_voters_count
    if remote_poll?
      voters_count || 0
    else
      multiple ? voters_count : votes_count
    end
  end

  private

  # 他サーバの投票の集計は、相手から届く値(自分の票も含む)で上書きする。自分の票は、それが届くまでの
  # あいだだけ集計に足しておく(Mastodonの PollVote#increment_counter_cache と VoteService と同じ)
  def count_own_votes_until_tallied(choices, first_vote)
    self.options = options.each_with_index.map do |option, index|
      choices.include?(index) ? option.merge('votes_count' => (option['votes_count'] || 0) + 1) : option
    end
    self.voters_count += 1 if first_vote && voters_count
  end

  def last_fetched_before_expiration?
    last_fetched_at.nil? || expires_at.nil? || last_fetched_at < expires_at
  end

  def time_passed_since_last_fetch?
    last_fetched_at.nil? || last_fetched_at < REFRESH_INTERVAL.ago
  end

  def refresh_key
    "poll_refresh:#{id}"
  end

  def validate_options_format
    return unless options

    unless options.is_a?(Array) && options.length >= 2
      errors.add(:options, 'must be an array with at least 2 options')
      return
    end

    # ローカル投稿は MAX_OPTIONS 個まで（Mastodon API互換）。リモートは取り込むときに MAX_REMOTE_OPTIONS 個までにする
    if object&.local? && options.length > MAX_OPTIONS
      errors.add(:options, "must have at most #{MAX_OPTIONS} options")
      return
    end

    options.each_with_index do |option, index|
      errors.add(:options, "option #{index + 1} must have a title") unless option.is_a?(Hash) && option['title'].present?

      if object&.local? && option['title'].to_s.length > MAX_OPTION_CHARS
        errors.add(:options, "option #{index + 1} title too long (maximum #{MAX_OPTION_CHARS} characters)")
      end
    end
  end

  # 締切までの長さを秒で比べる(Mastodonの PollExpirationValidator と同じ)。暦の1か月(月末から数えると
  # 短くなる)ではなく、instance API が返す max_expiration の秒数まで受け付ける
  def validate_expiry_time
    return unless expires_at
    return if remote_poll?

    remaining = expires_at - Time.current
    if remaining < MIN_EXPIRATION - 10.seconds
      errors.add(:expires_at, 'must be at least 5 minutes from now')
    elsif remaining > MAX_EXPIRATION
      errors.add(:expires_at, 'cannot be more than 1 month from now')
    end
  end

  def validate_not_expired_on_create
    return unless expires_at && new_record?
    return if remote_poll?

    return unless expires_at <= Time.current

    errors.add(:expires_at, 'cannot be in the past')
  end

  def calculate_vote_counts
    return unless object&.actor&.local?

    self.votes_count = poll_votes.count
    self.voters_count = poll_votes.distinct.count(:actor_id)
  end

  def serialize_options
    return [] unless options.is_a?(Array)

    if remote_poll?
      options.map do |option|
        {
          title: option['title'] || option[:title],
          votes_count: option['votes_count'] || 0
        }
      end
    elsif show_totals_now?
      # 全投票データを一度に取得してN+1クエリを回避
      vote_counts_by_choice = poll_votes.group(:choice).count

      options.each_with_index.map do |option, index|
        {
          title: option['title'] || option[:title],
          votes_count: vote_counts_by_choice[index] || 0
        }
      end
    else
      options.map { |option| { title: option['title'] || option[:title], votes_count: nil } }
    end
  end
end
