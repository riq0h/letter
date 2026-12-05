# frozen_string_literal: true

# Web(/login)のログインの記録。Cookieのセッションは、ここに記録が残っている間だけ有効にする。
# ログアウトやパスワードの変更で記録を消すと、複製されたCookieも使えなくなる
# (MastodonのSessionActivationにあたる)
class CreateWebSessions < ActiveRecord::Migration[8.0]
  def up
    return unless ActiveRecord::Base.connection_db_config.name == 'primary'
    return if table_exists?(:web_sessions)

    create_table :web_sessions do |t|
      t.references :actor, null: false, foreign_key: true
      t.string :session_id, null: false
      t.timestamps
    end

    add_index :web_sessions, :session_id, unique: true
  end

  def down
    return unless ActiveRecord::Base.connection_db_config.name == 'primary'

    drop_table :web_sessions, if_exists: true
  end
end
