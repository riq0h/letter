# frozen_string_literal: true

class PollExpirationNotifyJob < ApplicationJob
  queue_as :default

  def perform(poll_id)
    @poll = Poll.find(poll_id)

    return if missing_expiration?

    if not_due_yet?
      requeue!
      return
    end

    # リモートPollの最新結果を取得
    fetch_remote_poll_results(@poll) unless @poll.object.actor.local?

    # ローカルPollの場合は投票数を計算
    update_local_poll_counts if @poll.object.actor.local?

    # 通知を送信
    notify_local_voters!
    return unless @poll.object.actor.local?

    notify_poll_owner!
    # 締め切った結果を、投稿を届けた相手と投票した人のサーバへ配る
    # (Mastodonの PollExpirationNotifyWorker#notify_remote_voters_and_owner! と同じ)
    DistributePollUpdateJob.perform_later(@poll.object_id)
  rescue ActiveRecord::RecordNotFound
    Rails.logger.warn "🗳️  Poll #{poll_id} not found, skipping expiration notification"
    true
  rescue StandardError => e
    Rails.logger.error "🗳️  Failed to process expired poll #{poll_id}: #{e.message}"
    raise e
  end

  private

  def missing_expiration?
    @poll.expires_at.nil?
  end

  def not_due_yet?
    @poll.expires_at.present? && !@poll.expired?
  end

  def requeue!
    # まだ期限が来ていない場合は再スケジュール
    self.class.set(wait_until: @poll.expires_at + 5.minutes).perform_later(@poll.id)
    Rails.logger.debug { "🗳️  Poll #{@poll.id} not yet expired, rescheduled for #{@poll.expires_at + 5.minutes}" }
  end

  # 締め切った後の票数を元のサーバから取る。その投稿の id で応答した、作者本人の文書だけを反映する
  # (RefreshRemotePollJob と同じ取り方・確かめ方。Mastodonの ActivityPub::FetchRemotePollService も
  # 署名して取り、id の合う文書だけを使う)
  def fetch_remote_poll_results(poll)
    object = poll.object
    data = ActivityPubHttpClient.fetch_verified(object.ap_id, signing_actor: signing_actor(poll))

    if ActivityPubOrigin.authored_document?(data, id: object.ap_id, author: object.actor.ap_id)
      update_poll_from_remote_data(poll, data)
    else
      Rails.logger.warn "🗳️  Failed to fetch remote poll results for poll #{poll.id}"
    end
  rescue StandardError => e
    Rails.logger.error "🗳️  Failed to fetch remote poll results: #{e.message}"
  end

  # 投票したこのサーバのアカウントの鍵で署名する(フォロワー限定の投票は、署名の無い取得には返らない)
  def signing_actor(poll)
    poll.voters.where(local: true).order(:id).first || Actor.find_by(local: true)
  end

  def update_poll_from_remote_data(poll, data)
    return unless data.is_a?(Hash)

    # ActivityPubのQuestion/Pollオブジェクトからデータを抽出
    if data['oneOf'] || data['anyOf']
      poll_options = data['oneOf'] || data['anyOf']

      # 各選択肢の投票数を更新。選択肢の読み方と数の上限は、投票を取り込んだときと同じにして、手元の選択肢と順番をそろえる
      if poll_options.is_a?(Array)
        vote_counts = Poll.options_from_activitypub(data).pluck('votes_count')

        # pollのoptionsを投票数で更新
        updated_options = poll.options.each_with_index.map do |option, index|
          option.merge('votes_count' => vote_counts[index] || 0)
        end

        # コールバックをスキップしてリモートデータで更新。取得した時刻も残し、表示したときに取り直さないようにする
        votes_count_value = vote_counts.sum
        voters_count_value = data['votersCount'] || vote_counts.sum

        poll.update_columns(
          options: updated_options,
          votes_count: votes_count_value,
          voters_count: voters_count_value,
          last_fetched_at: Time.current
        )
      end
    end
  rescue StandardError => e
    Rails.logger.error "🗳️  Failed to parse remote poll data: #{e.message}"
  end

  def update_local_poll_counts
    @poll.votes_count = @poll.poll_votes.count
    @poll.voters_count = @poll.poll_votes.distinct.count(:actor_id)
    @poll.save!(validate: false)
  end

  def notify_local_voters!
    # 投票に参加したローカルユーザに通知
    local_voters = @poll.voters.where(local: true).distinct

    local_voters.find_each do |user|
      create_poll_notification(user, @poll)
    end
  end

  def notify_poll_owner!
    # Poll作成者に通知（既に投票者として通知されていない場合）
    # 作成者がリモートユーザの場合は通知を作成しない（読まれることがない）
    creator = @poll.object.actor
    return unless creator&.local?
    return if @poll.voters.where(local: true).exists?(id: creator.id)

    create_poll_notification(creator, @poll)
  end

  def create_poll_notification(user, poll)
    # 既に通知が存在する場合はスキップ
    return if Notification.exists?(
      account: user,
      notification_type: 'poll',
      activity_type: 'ActivityPubObject',
      activity_id: poll.object.id
    )

    Notification.safe_create!(
      account: user,
      notification_type: 'poll',
      from_account: poll.object.actor,
      activity_type: 'ActivityPubObject',
      activity_id: poll.object.id
    )
  rescue StandardError => e
    Rails.logger.error "🗳️  Failed to create poll notification: #{e.message}"
    raise e
  end
end
