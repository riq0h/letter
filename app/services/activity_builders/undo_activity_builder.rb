# frozen_string_literal: true

module ActivityBuilders
  # 取り消し(Undo)を組み立てる。Mastodonと同じく、取り消す活動(Follow/Like/Announce)を
  # 元のidのままobjectに埋め込む。これらのidは取得できるURLではないので、idの文字列だけを送ると、
  # 受け取った側は何の取り消しかを確かめられない。
  # お気に入りとブーストの元のActivityは取り消しと同時に消えるので、埋め込む内容は
  # Undoを作るときにraw_dataへ残しておく
  class UndoActivityBuilder
    def self.follow_object(follow)
      {
        'id' => follow.follow_activity_ap_id,
        'type' => 'Follow',
        'actor' => follow.actor.ap_id,
        'object' => follow.target_actor.ap_id
      }
    end

    def self.like_object(like_activity)
      {
        'id' => like_activity.ap_id,
        'type' => 'Like',
        'actor' => like_activity.actor.ap_id,
        'object' => like_activity.target_ap_id
      }
    end

    def self.announce_object(announce_activity)
      AnnounceActivityBuilder.new(announce_activity).build.except('@context')
    end

    # Undoのraw_dataに残す形
    def self.raw_data_for(undone_object)
      { 'object' => undone_object }.to_json
    end

    # 埋め込む活動。残っていなければ、取り消す活動のidだけを返す
    def self.undone_object(activity)
      embedded = JSON.parse(activity.raw_data.presence || '{}')['object']
      embedded.is_a?(Hash) ? embedded : activity.target_ap_id
    rescue JSON::ParserError
      activity.target_ap_id
    end

    def initialize(activity)
      @activity = activity
    end

    def build
      undone_object = self.class.undone_object(@activity)

      {
        '@context' => Rails.application.config.activitypub.context_url,
        'id' => @activity.ap_id,
        'type' => 'Undo',
        'actor' => @activity.actor.ap_id,
        'published' => @activity.published_at.iso8601
      }.tap do |data|
        data['object'] = undone_object if undone_object
        # ブーストの取り消しは、ブーストと同じ宛先を書く
        data['to'] = undone_object['to'] if undone_object.is_a?(Hash) && undone_object['to'].present?
      end
    end
  end
end
