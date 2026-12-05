# frozen_string_literal: true

module ActivityBuilders
  # 削除(Delete)を組み立てる。Mastodonと同じく、公開範囲によらず宛先にPublicを書く
  # (to/ccにPublicの無いDeleteを中継しないリレーがある)。
  # 投稿の削除では、objectを投稿のidを持つTombstoneにする。投稿以外の削除
  # (引用の承認の取り消し・アカウントの削除)は、作るときにobjectをraw_dataへ残してあり、それをそのまま送る
  class DeleteActivityBuilder
    def self.raw_data_for(object)
      { 'object' => object }.to_json
    end

    def initialize(activity)
      @activity = activity
    end

    def build
      {
        '@context' => Rails.application.config.activitypub.context_url,
        'id' => @activity.ap_id,
        'type' => 'Delete',
        'actor' => @activity.actor.ap_id,
        'published' => @activity.published_at.iso8601,
        'to' => [Rails.application.config.activitypub.public_collection_url],
        'object' => stored_object || tombstone
      }
    end

    private

    def stored_object
      JSON.parse(@activity.raw_data.presence || '{}')['object'].presence
    rescue JSON::ParserError
      nil
    end

    def tombstone
      {
        'id' => @activity.target_ap_id,
        'type' => 'Tombstone',
        'atomUri' => @activity.target_ap_id
      }
    end
  end
end
