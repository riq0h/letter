# frozen_string_literal: true

# 会話(スレッド)のミュート。ミュートした会話の投稿についての通知を作らない
# (Mastodonの conversation_mutes と同じ)。会話は objects.conversation_ap_id で表す
class CreateConversationMutes < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:actors)
    return if table_exists?(:conversation_mutes)

    create_table :conversation_mutes do |t|
      t.references :actor, null: false, foreign_key: true, index: false
      t.string :conversation_ap_id, null: false
      t.timestamps
    end

    add_index :conversation_mutes, %i[actor_id conversation_ap_id], unique: true
  end

  def down
    drop_table :conversation_mutes, if_exists: true
  end
end
