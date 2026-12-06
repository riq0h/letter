# frozen_string_literal: true

class Poll < ApplicationRecord
  # 他サーバの投票から取り込む選択肢の数の上限。超えた分は捨て、投票は取り込む。
  # Mastodonは500(ActivityPub::Parser::PollParser::MAX_ITEMS)。その2倍
  MAX_REMOTE_OPTIONS = 1_000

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
  # 選択肢の形(Hash)でない項目は除き、票数が整数でなければ0にする。取り込むときも、票数の更新を受けたときも使う
  def self.options_from_activitypub(object_data)
    items = object_data['oneOf'] || object_data['anyOf']
    Array.wrap(items).grep(Hash).first(MAX_REMOTE_OPTIONS).map do |item|
      votes = item['replies'].is_a?(Hash) ? item['replies']['totalItems'] : nil
      { 'title' => item['name'], 'votes_count' => votes.is_a?(Integer) ? votes : 0 }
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

  def validate_options_format
    return unless options

    unless options.is_a?(Array) && options.length >= 2
      errors.add(:options, 'must be an array with at least 2 options')
      return
    end

    # ローカル投稿は4個まで（Mastodon API互換）。リモートは取り込むときに MAX_REMOTE_OPTIONS 個までにする
    if object&.local? && options.length > 4
      errors.add(:options, 'must have at most 4 options')
      return
    end

    options.each_with_index do |option, index|
      errors.add(:options, "option #{index + 1} must have a title") unless option.is_a?(Hash) && option['title'].present?

      errors.add(:options, "option #{index + 1} title too long (maximum 50 characters)") if object&.local? && option['title'].to_s.length > 50
    end
  end

  def validate_expiry_time
    return unless expires_at
    return if remote_poll?

    min_expiry = 5.minutes.from_now - 10.seconds
    max_expiry = 1.month.from_now

    if expires_at < min_expiry
      errors.add(:expires_at, 'must be at least 5 minutes from now')
    elsif expires_at > max_expiry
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
