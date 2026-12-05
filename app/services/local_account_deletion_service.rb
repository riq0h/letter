# frozen_string_literal: true

# このサーバのアカウントを、投稿や関係ごと消す(管理ツールのアカウント削除)。
#
# 消す行はモデルの関連(dependent)に任せるので、アカウントを指す行が残って外部キーで止まることがない。
# 投稿ごとの削除(Delete)は送らず、アカウントの削除(Delete)を1回だけ送る(MastodonのDeleteAccountServiceと同じ)。
# 件数の多いものは1件ずつ別のトランザクションで消し、書き込みのロックを長く握らない(DeleteRemoteActorJobと同じ)。
# 途中で止まっても、消し終えたものは依存する行ごと消えている。もう一度実行すれば残りを消せる
class LocalAccountDeletionService
  include DatabaseLockRetryable

  # 投稿のほかに1件ずつ消すもの。消すときに、件数の更新・ホームやストリーミングからの削除・ファイルの削除が伴う
  DESTROYED_IN_BATCHES = %i[reblogs favourites media_attachments].freeze
  # 消すときに何も伴わないもの。まとめて消す
  DELETED_IN_BATCHES = %i[activities notifications sent_notifications mentions bookmarks].freeze
  BATCH_SIZE = 50
  DELETE_BATCH_SIZE = 1000
  PAUSE_BETWEEN_BATCHES = 0.2

  Result = Data.define(:username, :inbox_count)

  # 管理ツールで入力された指定(ユーザ名、または数字だけならID)から、このサーバのアカウントを探す。
  # 他サーバのアカウントは対象にしない。数字だけのユーザ名もあるので、ユーザ名を先に探す
  def self.find_account(identifier)
    identifier = identifier.to_s.strip
    return if identifier.empty?

    Actor.local.find_by(username: identifier) ||
      (Actor.local.find_by(id: identifier) if identifier.match?(/\A\d+\z/))
  end

  def initialize(actor)
    raise ArgumentError, 'only an account of this server can be deleted' unless actor&.local?

    @actor = actor
  end

  def call
    inboxes = delivery_inboxes

    destroy_in_batches(actor.objects) { |status| status.deleted_with_account = true }
    DESTROYED_IN_BATCHES.each { |name| destroy_in_batches(actor.public_send(name)) }
    DELETED_IN_BATCHES.each { |name| delete_in_batches(actor.public_send(name)) }
    HomeFeedManager.remove_by_actor(actor.id)

    deliver_deletion(inboxes)
    with_database_lock_retry { actor.reload.destroy! }
    clear_home_feed_without_owner

    Result.new(username: actor.username, inbox_count: inboxes.size)
  end

  private

  attr_reader :actor

  # アカウントの削除を届ける宛先。フォロワーと購読中のリレー(MastodonのDeleteAccountServiceと同じ)に、
  # フォローしている相手と承認待ちのフォローの相手を加え、相手のサーバに残るフォローの関係も消してもらう
  def delivery_inboxes
    related = Actor.where(id: Follow.where(target_actor_id: actor.id).select(:actor_id))
                   .or(Actor.where(id: Follow.where(actor_id: actor.id).select(:target_actor_id)))

    (Actor.delivery_inboxes(related) + Relay.enabled.pluck(:inbox_url)).uniq
  end

  def destroy_in_batches(relation)
    relation.in_batches(of: BATCH_SIZE) do |batch|
      batch.each do |record|
        yield record if block_given?
        with_database_lock_retry { record.destroy! }
      end
      sleep PAUSE_BETWEEN_BATCHES
    end
  end

  def delete_in_batches(relation)
    relation.in_batches(of: DELETE_BATCH_SIZE) do |batch|
      with_database_lock_retry { batch.delete_all }
      sleep PAUSE_BETWEEN_BATCHES
    end
  end

  # アカウントを消す前に送る。相手のサーバが署名の鍵を取りに来ても、まだ応えられる。
  # 届かなかった宛先への送り直しは行われない(送り直すときには、署名する鍵が消えている)
  def deliver_deletion(inboxes)
    return if inboxes.empty?

    activity = Activity.find_or_create_by!(ap_id: "#{actor.ap_id}#delete") do |deletion|
      deletion.assign_attributes(
        activity_type: 'Delete', actor: actor, target_ap_id: actor.ap_id, local: true, processed: true,
        raw_data: ActivityBuilders::DeleteActivityBuilder.raw_data_for(actor.ap_id)
      )
    end
    SendActivityJob.perform_now(activity.id, inboxes)
  end

  # ホームのエントリは、このサーバのアカウントで1つを共有している。アカウントが残っていなければ、
  # 消したアカウントがフォローしていた相手の分も含めて片付ける(Mastodonの purge_feeds! と同じ)
  def clear_home_feed_without_owner
    HomeFeedEntry.delete_all unless Actor.local.exists?
  end
end
