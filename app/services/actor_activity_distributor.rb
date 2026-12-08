# frozen_string_literal: true

class ActorActivityDistributor
  # 変わったら他サーバへUpdateを配る列。どれもActorSerializerの出力に載る
  PROFILE_ATTRIBUTES = %w[display_name note discoverable indexable manually_approves_followers fields actor_type
                          avatar_description header_description also_known_as attribution_domains
                          show_media show_media_replies show_featured].freeze

  def initialize(actor)
    @actor = actor
  end

  def should_distribute_profile_update?
    return false unless actor.local?
    return false unless actor.saved_changes.keys.intersect?(PROFILE_ATTRIBUTES)

    true
  end

  # 1回の保存でアバター・ヘッダー・自己紹介などをまとめて変えても、配るUpdateは1回になる
  # (SendProfileUpdateJob.enqueue_debounced)
  def distribute_profile_update
    return unless should_distribute_profile_update?

    Rails.logger.info "👤 Distributing profile update for #{actor.username}"
    SendProfileUpdateJob.enqueue_debounced(actor.id)
  end

  # プロフィールを保存する操作が成功したときに配る。値が変わらない保存でも配る(Mastodonと同じ。連合の文書には
  # コードで決まる項目(url など)もあるので、保存し直せば今の文書が届く)。同じ保存で列が変わって積まれた分
  # (after_update)や画像を付けた分とは、まだ送っていない印で1回にまとまる
  def distribute_saved_profile
    SendProfileUpdateJob.enqueue_debounced(actor.id)
  end

  # 画像変更時に直接呼び出すメソッド
  def distribute_profile_update_for_image_change
    return unless actor.local?

    Rails.logger.info "👤 Distributing profile update for image change for #{actor.username}"
    SendProfileUpdateJob.enqueue_debounced(actor.id)
  end

  private

  attr_reader :actor
end
