# frozen_string_literal: true

# アカウントごとの上限(user_limits)の表を消す。上限は Actor の検証(ローカルのアカウントは1つまで)で決めていて、
# この表を読み書きするコードは無い。表は3つのデータベースすべてにあるので、無いデータベースでは何もしない
class DropUserLimits < ActiveRecord::Migration[8.0]
  def up
    drop_table :user_limits if table_exists?(:user_limits)
  end

  def down
    return if table_exists?(:user_limits)

    create_table :user_limits do |t|
      t.references :actor, null: false, foreign_key: true, index: false
      t.string :limit_type, null: false
      t.integer :limit_value, null: false
      t.integer :current_usage, default: 0
      t.datetime :reset_at
      t.boolean :enabled, default: true, null: false
      t.timestamps
    end
    add_index :user_limits, %i[actor_id limit_type], unique: true
    add_index :user_limits, :enabled
  end
end
