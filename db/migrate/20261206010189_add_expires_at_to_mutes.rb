# frozen_string_literal: true

# アカウントのミュートの期限(Mastodonの mutes.expires_at と同じ)。NULLは無期限
class AddExpiresAtToMutes < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:mutes)
    return if column_exists?(:mutes, :expires_at)

    add_column :mutes, :expires_at, :datetime
  end

  def down
    return unless table_exists?(:mutes)
    return unless column_exists?(:mutes, :expires_at)

    remove_column :mutes, :expires_at
  end
end
