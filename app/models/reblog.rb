# frozen_string_literal: true

class Reblog < ApplicationRecord
  include ApIdGeneration
  include NotificationCreation
  include ObjectCounterManagement

  belongs_to :actor, class_name: 'Actor'
  belongs_to :object, class_name: 'ActivityPubObject'

  validates :actor_id, uniqueness: { scope: :object_id }

  tracks_object_counter :reblogs_count
  after_create :create_notification_for_reblog
  # ブーストを取り消したら、その通知も消す(Mastodonはブーストの投稿と一緒に通知を消す)
  after_destroy -> { Notification.remove_for_interaction!('reblog', self) }
  # ブーストを取り消したら、タイムラインからも消えるよう配る(Streaming::Hub)
  after_commit :publish_deletion_to_streaming, on: :destroy
  after_commit :remove_from_home_feed, on: :destroy
  # このサーバのアカウントの投稿数はブーストも数える(Mastodonと同じ)
  after_commit :update_actor_posts_count, on: %i[create destroy], if: -> { actor&.local? }

  # 他サーバから届いたブーストを記録する。記録済みなら nil。同時に届いた2つ目は、存在の確認をすり抜けて
  # 作成の検証か一意索引で重複に当たるので、記録済みとして扱う
  def self.record_received(actor:, object:, ap_id:)
    return nil if exists?(actor: actor, object: object)

    create!(actor: actor, object: object, ap_id: ap_id)
  rescue ActiveRecord::RecordNotUnique
    nil
  rescue ActiveRecord::RecordInvalid => e
    raise unless duplicate_error?(e.record)

    nil
  end

  # 検証の失敗が、同じ記録がすでにあることによるものか
  def self.duplicate_error?(record)
    record.errors.any? { |error| error.type == :taken }
  end

  # created_atとidからSnowflake互換IDを導出する
  # タイムスタンプ部分はcreated_at、シーケンス部分はid % 65536
  def timeline_id
    timestamp_ms = Letter::Snowflake.timestamp_to_ms(created_at)
    sequence = id % (1 << Letter::Snowflake::SEQUENCE_BITS)
    ((timestamp_ms << Letter::Snowflake::SEQUENCE_BITS) | sequence).to_s
  end

  private

  def publish_deletion_to_streaming
    StreamingEvent.publish_delete(timeline_id, public_visibility: false)
  end

  def remove_from_home_feed
    HomeFeedManager.remove_reblog(id)
  end

  def update_actor_posts_count
    actor.update_posts_count!
  rescue StandardError => e
    Rails.logger.error "Failed to update actor posts count: #{e.message}"
  end
end
