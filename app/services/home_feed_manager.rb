# frozen_string_literal: true

class HomeFeedManager
  # フォローしたときにホームへ入れる、相手の最近の投稿とブーストを合わせた数(Mastodonは合わせて200件。方針どおり約2倍)
  MERGE_LIMIT = 400
  # 同じ投稿をまとめて見せる範囲。ホームの新しい方からこの件数の中に同じ投稿(元の投稿かそのブースト)があれば、
  # 重ねて入れない(MastodonのFeedManager::REBLOG_FALLOFFは80件。方針どおり約2倍)
  REBLOG_FALLOFF = 160

  class << self
    # publish: false なら、ホームを見ている接続に配らない(入れ直すとき。restore_aggregated)
    def add_status(object, publish: true)
      return unless eligible_status?(object)

      user = local_user
      return unless user

      # 作者のフォロー(自分の投稿やフォローしていない相手ならnil)。ホームに入れるかと通知の判定の両方に使う
      follow = follow_of(object.actor_id, user)
      return unless should_appear_in_feed?(object, user, follow)
      # 元の投稿より先にブーストが届いて、もうホームの新しい方に出ていれば入れない(Mastodonの add_to_feed と同じ)
      return if recently_in_feed?(object.id, reblogs_only: true)

      result = HomeFeedEntry.insert(
        { sort_id: object.id.to_s, object_id: object.id.to_s, reblog_id: nil,
          actor_id: object.actor_id, created_at: Time.current },
        unique_by: :sort_id
      )
      return unless publish

      publish_to_streaming(result, object.id, user)
      notify_about_new_status(object, follow) if result.rows.any?
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to add status #{object.id}: #{e.message}"
    end

    def add_reblog(reblog, publish: true)
      return unless reblog
      return unless followed_actor_ids.include?(reblog.actor_id)
      # ブーストを出さない設定の相手(Mastodonの filter_from_home の hiding_reblogs と同じ)
      return if hidden_reblog_actor_ids.include?(reblog.actor_id)
      return unless %w[public unlisted].include?(reblog.object&.visibility)
      # 同じ投稿(元の投稿か、ほかの人のブースト)がもうホームの新しい方にあれば入れない
      # (Mastodonの「ブーストをまとめる」と同じ。フォロー中の何人かが同じ投稿をブーストしても1回だけ出る)
      return if recently_in_feed?(reblog.object_id)

      result = HomeFeedEntry.insert(
        { sort_id: reblog.timeline_id, object_id: reblog.object_id.to_s, reblog_id: reblog.id,
          actor_id: reblog.actor_id, created_at: Time.current },
        unique_by: :sort_id
      )
      publish_to_streaming(result, reblog.timeline_id) if publish
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to add reblog #{reblog.id}: #{e.message}"
    end

    def remove_by_object(object_id)
      HomeFeedEntry.where(object_id: object_id.to_s).delete_all
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to remove object #{object_id}: #{e.message}"
    end

    # ブーストのエントリを外す。そのブーストにまとめていた同じ投稿は、入れ直す(restore_aggregated)
    def remove_reblog(reblog_id)
      object_id = HomeFeedEntry.where(reblog_id: reblog_id).pick(:object_id)
      return unless object_id

      HomeFeedEntry.where(reblog_id: reblog_id).delete_all
      restore_aggregated(object_id, reblog_id)
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to remove reblog #{reblog_id}: #{e.message}"
    end

    # ブーストを出さない設定にした相手のブーストを、ホームから外す。まとめていた同じ投稿は入れ直す
    def remove_reblogs_by_actor(actor_id)
      return unless hidden_reblog_actor_ids.include?(actor_id)

      HomeFeedEntry.where(actor_id: actor_id).where.not(reblog_id: nil).pluck(:reblog_id).each do |reblog_id|
        remove_reblog(reblog_id)
      end
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to remove reblogs of actor #{actor_id}: #{e.message}"
    end

    # フォローした相手の最近の投稿とブーストを、合わせて新しい順に MERGE_LIMIT 件まで入れる
    # (Mastodonの merge_into_home と同じ)。ホームに MERGE_LIMIT 件以上あるときは、ホームにある最も古い
    # エントリより新しいものだけを入れる。ホームを作っていない(空の)ときは何もしない
    def merge_actor(actor_id)
      return unless populated?
      return unless followed_actor_ids.include?(actor_id)

      oldest = HomeFeedEntry.count >= MERGE_LIMIT ? HomeFeedEntry.minimum(:sort_id).to_i : 0
      reblog_entries = hidden_reblog_actor_ids.include?(actor_id) ? [] : recent_reblog_entries(actor_id)
      entries = (recent_status_entries(actor_id) + reblog_entries)
                .max_by(MERGE_LIMIT) { |entry| entry[:sort_id].to_i }
                .select { |entry| entry[:sort_id].to_i >= oldest }
      HomeFeedEntry.insert_all(entries, unique_by: :sort_id) if entries.any?
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to merge actor #{actor_id}: #{e.message}"
    end

    # フォローをやめたタグで入った投稿を、ホームから外す(Mastodonの FeedManager#unmerge_tag_from_home と同じ)。
    # 外すのは、そのタグが付き、自分でもフォロー中の人でもない人の投稿で、ほかのフォロー中のタグが付いていないもの。
    # ブーストのエントリはタグで入ったものではないので残す。外した投稿を、ホームにまとめられて入らなかった
    # フォロー中の人のブーストがあれば、それを入れ直す(restore_aggregated と同じ)。ホームは別のデータベースに
    # あるので、ホームの投稿のidを読んでから投稿を絞る
    def unmerge_tag(tag_id)
      user = local_user
      return unless user

      entry_object_ids = HomeFeedEntry.where(reblog_id: nil).pluck(:object_id)
      return if entry_object_ids.empty?

      object_ids = ActivityPubObject.where(id: entry_object_ids)
                                    .tagged_with(tag_id)
                                    .tagged_with_none(user.followed_tags.pluck(:tag_id))
                                    .where.not(actor_id: followed_actor_ids)
                                    .pluck(:id)
      return if object_ids.empty?

      HomeFeedEntry.where(reblog_id: nil, object_id: object_ids.map(&:to_s)).delete_all
      restore_reblogs_of(object_ids)
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to unmerge tag #{tag_id}: #{e.message}"
    end

    def remove_by_actor(actor_id)
      HomeFeedEntry.where(actor_id: actor_id).delete_all
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to remove actor #{actor_id}: #{e.message}"
    end

    def populated?
      HomeFeedEntry.exists?
    rescue StandardError
      false
    end

    def backfill!
      user = local_user
      return unless user

      Rails.logger.info '[HomeFeed] Starting backfill...'

      backfill_statuses(user)
      backfill_reblogs(user)

      Rails.logger.info "[HomeFeed] Backfill complete. Total entries: #{HomeFeedEntry.count}"
    end

    def followed_actor_ids
      user = local_user
      return [] unless user

      user.followed_actors.pluck(:id) + [user.id]
    end

    # フォロー中で、ブーストをホームに出さない設定(follows.show_reblogs が偽)の相手
    def hidden_reblog_actor_ids
      user = local_user
      return [] unless user

      user.follows.accepted.where(show_reblogs: false).pluck(:target_actor_id)
    end

    private

    def local_user
      Actor.find_by(local: true)
    end

    # ホームに出ていたブーストが外れたとき、そのブーストにまとめていた同じ投稿を入れ直す。
    # 後から届いたフォロー中の人のブーストがあれば最も古いもの(MastodonのFeedManager#remove_from_feedと同じ)、
    # 無ければ元の投稿を、ホームに出る投稿(作者をフォロー中など)のときだけ入れる(Mastodonは元の投稿までは入れ直さない)。
    # 入れ直すのは新しく届いたものではないので、ホームを見ている接続には配らない(Mastodonと同じ)
    def restore_aggregated(object_id, removed_reblog_id)
      later_reblog = Reblog.where(object_id: object_id, actor_id: followed_actor_ids - hidden_reblog_actor_ids)
                           .where('reblogs.id > ?', removed_reblog_id).order(:id).first
      return add_reblog(later_reblog, publish: false) if later_reblog

      add_status(ActivityPubObject.find_by(id: object_id), publish: false)
    end

    # ホームから外した投稿について、フォロー中の人のブーストがあり、そのブーストがまだホームに無ければ、
    # 最も古いものを入れる。入れ直すのは新しく届いたものではないので、ホームを見ている接続には配らない
    def restore_reblogs_of(object_ids)
      in_feed = HomeFeedEntry.where(object_id: object_ids.map(&:to_s)).where.not(reblog_id: nil).pluck(:object_id)
      reblog_ids = Reblog.where(object_id: object_ids, actor_id: followed_actor_ids - hidden_reblog_actor_ids)
                         .where.not(object_id: in_feed)
                         .group(:object_id).minimum(:id).values
      Reblog.where(id: reblog_ids).includes(:object).find_each { |reblog| add_reblog(reblog, publish: false) }
    end

    # ホームの新しい方から REBLOG_FALLOFF 件の中に、object_id の投稿のエントリがあるか。
    # reblogs_only なら、ブーストのエントリだけを見る
    def recently_in_feed?(object_id, reblogs_only: false)
      recent = HomeFeedEntry.order(sort_id: :desc).limit(REBLOG_FALLOFF).pluck(:object_id, :reblog_id)
      recent.any? { |entry_object_id, reblog_id| entry_object_id == object_id.to_s && (!reblogs_only || reblog_id.present?) }
    end

    # 新しく加わったときだけ、ホームを見ている接続に配る(Streaming::Hub)
    def publish_to_streaming(insert_result, sort_id, user = local_user)
      return if insert_result.rows.empty?

      StreamingEvent.publish_home(sort_id, user.id) if user
    end

    def eligible_status?(object)
      return false unless object
      return false unless %w[Note Question].include?(object.object_type)
      return false if object.is_pinned_only

      true
    end

    # follow は作者のフォロー(follow_of で読んだもの)。ここで問い合わせるのは、フォロー中タグとの照合の1回だけ
    def should_appear_in_feed?(object, user, follow)
      # フォロー中アクター or 自分自身の投稿。フォローで言語を選んでいれば、その言語の投稿だけ
      # (Mastodonの filter_from_home と同じ。フォロー中タグの投稿には言語の指定を当てない)
      return true if (follow || object.actor_id == user.id) && (follow.nil? || follow.wants_language?(object.language))

      # フォロー中タグにマッチ（publicのみ）
      object.visibility == 'public' && ObjectTag.exists?(object_id: object.id, tag_id: user.followed_tags.select(:tag_id))
    end

    def follow_of(actor_id, user = local_user)
      return unless user

      user.follows.accepted.find_by(target_actor_id: actor_id)
    end

    # 通知を有効にした相手(follows.notify)の新しい投稿を通知する(Mastodonの FeedInsertWorker#notify? と同じ)。
    # ブースト・他人への返信・フォローで選んでいない言語の投稿・ミュートした相手の投稿は通知しない。
    # 公開範囲は見ないので、自分宛のダイレクトの投稿も通知する
    def notify_about_new_status(object, follow)
      return unless follow&.notify?
      return unless follow.wants_language?(object.language)
      return if reply_to_someone_else?(object)
      return if follow.actor.muting?(object.actor)

      Notification.create_status_notification(object, follow.actor)
    rescue StandardError => e
      Rails.logger.warn "[HomeFeed] Failed to notify about status #{object.id}: #{e.message}"
    end

    def reply_to_someone_else?(object)
      return false if object.in_reply_to_ap_id.blank?

      ActivityPubObject.where(ap_id: object.in_reply_to_ap_id).pick(:actor_id) != object.actor_id
    end

    def backfill_statuses(user)
      f_ids = user.followed_actors.pluck(:id) + [user.id]
      f_tag_ids = user.followed_tags.pluck(:tag_id)

      # フォロー中アクターの投稿
      ActivityPubObject.where(actor_id: f_ids, object_type: %w[Note Question], is_pinned_only: false)
                       .order(id: :desc)
                       .find_in_batches(batch_size: 1000) do |batch|
                         entries = batch.map do |obj|
                           { sort_id: obj.id.to_s, object_id: obj.id.to_s, reblog_id: nil,
                             actor_id: obj.actor_id, created_at: obj.created_at }
                         end
                         HomeFeedEntry.insert_all(entries, unique_by: :sort_id) if entries.any?
      end

      # フォロー中タグの投稿（publicのみ）
      return unless f_tag_ids.any?

      tag_object_ids = ObjectTag.where(tag_id: f_tag_ids).pluck(:object_id)
      return unless tag_object_ids.any?

      ActivityPubObject.where(id: tag_object_ids, object_type: %w[Note Question],
                              is_pinned_only: false, visibility: 'public')
                       .where.not(actor_id: f_ids) # 既にフォロー中アクターで追加済みを除外
                       .find_in_batches(batch_size: 1000) do |batch|
                         entries = batch.map do |obj|
                           { sort_id: obj.id.to_s, object_id: obj.id.to_s, reblog_id: nil,
                             actor_id: obj.actor_id, created_at: obj.created_at }
                         end
                         HomeFeedEntry.insert_all(entries, unique_by: :sort_id) if entries.any?
      end
    end

    def recent_status_entries(actor_id)
      follow = follow_of(actor_id)
      ActivityPubObject.where(actor_id: actor_id, object_type: %w[Note Question], is_pinned_only: false,
                              visibility: %w[public unlisted private])
                       .order(id: :desc).limit(MERGE_LIMIT)
                       .pluck(:id, :created_at, :language)
                       .filter_map do |id, created_at, language|
                         next unless follow.nil? || follow.wants_language?(language)

                         { sort_id: id.to_s, object_id: id.to_s, reblog_id: nil, actor_id: actor_id, created_at: created_at }
      end
    end

    def recent_reblog_entries(actor_id)
      Reblog.joins(:object)
            .where(actor_id: actor_id, objects: { visibility: %w[public unlisted] })
            .order(created_at: :desc).limit(MERGE_LIMIT)
            .map do |reblog|
              { sort_id: reblog.timeline_id, object_id: reblog.object_id.to_s, reblog_id: reblog.id,
                actor_id: actor_id, created_at: reblog.created_at }
      end
    end

    def backfill_reblogs(user)
      f_ids = user.followed_actors.pluck(:id) + [user.id] - hidden_reblog_actor_ids

      Reblog.joins(:object)
            .where(actor_id: f_ids)
            .where(objects: { visibility: %w[public unlisted] })
            .find_in_batches(batch_size: 1000) do |batch|
              entries = batch.map do |reblog|
                { sort_id: reblog.timeline_id, object_id: reblog.object_id.to_s, reblog_id: reblog.id,
                  actor_id: reblog.actor_id, created_at: reblog.created_at }
              end
              HomeFeedEntry.insert_all(entries, unique_by: :sort_id) if entries.any?
      end
    end
  end
end
