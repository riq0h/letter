# frozen_string_literal: true

# アカウント検索で、ユーザ名・表示名の途中の文字からも既知のアカウントを探せるようにする。
# 日本語の表示名には語の区切りが無く、前方一致だけでは「山田太郎」を「太郎」で探せない。
# actor_search は trigram(3文字単位)の全文検索表で、rowid が actors.id。凍結されていないアカウントだけを載せ、
# actors のトリガーで同期する。actors は3つのデータベースすべてにあるので、検索表とトリガーも3つすべてに
# 作られる(queue・cache の actors は空)。actors の無いデータベースでは何もしない。
# actors を写して入れ替えるマイグレーションを書くときは、この up と同じ手順でトリガーと表を作り直す
class CreateActorSearch < ActiveRecord::Migration[8.0]
  TABLE = 'actor_search'
  TRIGGERS = %w[actors_search_insert actors_search_update actors_search_delete].freeze
  ROW = "NEW.id, NEW.username, COALESCE(NEW.display_name, '')"

  def up
    return unless table_exists?(:actors)

    drop_search
    execute "CREATE VIRTUAL TABLE #{TABLE} USING fts5(username, display_name, tokenize='trigram')"
    execute <<~SQL.squish
      INSERT INTO #{TABLE}(rowid, username, display_name)
      SELECT id, username, COALESCE(display_name, '') FROM actors WHERE suspended IS NOT 1
    SQL
    create_triggers
  end

  def down
    return unless table_exists?(:actors)

    drop_search
  end

  private

  def drop_search
    TRIGGERS.each { |trigger| execute "DROP TRIGGER IF EXISTS #{trigger}" }
    execute "DROP TABLE IF EXISTS #{TABLE}"
  end

  def create_triggers
    execute <<~SQL.squish
      CREATE TRIGGER actors_search_insert AFTER INSERT ON actors
      WHEN NEW.suspended IS NOT 1
      BEGIN
        INSERT INTO #{TABLE}(rowid, username, display_name) VALUES (#{ROW});
      END
    SQL
    execute <<~SQL.squish
      CREATE TRIGGER actors_search_update AFTER UPDATE OF id, username, display_name, suspended ON actors
      WHEN OLD.id IS NOT NEW.id OR OLD.username IS NOT NEW.username
        OR OLD.display_name IS NOT NEW.display_name OR OLD.suspended IS NOT NEW.suspended
      BEGIN
        DELETE FROM #{TABLE} WHERE rowid = OLD.id;
        INSERT INTO #{TABLE}(rowid, username, display_name) SELECT #{ROW} WHERE NEW.suspended IS NOT 1;
      END
    SQL
    execute <<~SQL.squish
      CREATE TRIGGER actors_search_delete AFTER DELETE ON actors
      BEGIN
        DELETE FROM #{TABLE} WHERE rowid = OLD.id;
      END
    SQL
  end
end
