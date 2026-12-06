# frozen_string_literal: true

# 投稿の更新で検索用の表(post_search)を作り直すトリガーを、検索に関わる列が更新されたときだけ動かす。
# お気に入り・ブースト・返信の数などの更新では、本文の全文索引(trigram)を作り直さない。
# 検索の対象(自分のサーバの公開のNote)でなくなった投稿は、検索用の表から消す。
# トリガーが投稿のIDで行を探すので、post_search(object_id) に索引を持つ
class LimitPostSearchTriggerToIndexedColumns < ActiveRecord::Migration[8.0]
  TRIGGER = 'objects_search_update'
  INDEX = 'index_post_search_on_object_id'
  COLUMNS = %w[content content_plaintext visibility object_type local actor_id].freeze

  def up
    return unless search_tables?

    execute "CREATE INDEX IF NOT EXISTS #{INDEX} ON post_search (object_id)"
    execute "DROP TRIGGER IF EXISTS #{TRIGGER}"
    execute <<~SQL.squish
      CREATE TRIGGER #{TRIGGER} AFTER UPDATE OF #{COLUMNS.join(', ')} ON objects
      WHEN OLD.local = 1 OR NEW.local = 1
      BEGIN
        DELETE FROM post_search WHERE object_id = OLD.id;
        INSERT INTO post_search(object_id, content, content_plaintext, actor_username)
        SELECT NEW.id, NEW.content, NEW.content_plaintext, actors.username
        FROM actors
        WHERE actors.id = NEW.actor_id
          AND NEW.object_type = 'Note' AND NEW.visibility = 'public' AND NEW.local = 1;
      END
    SQL
  end

  def down
    return unless search_tables?

    execute "DROP TRIGGER IF EXISTS #{TRIGGER}"
    execute <<~SQL.squish
      CREATE TRIGGER #{TRIGGER} AFTER UPDATE ON objects
      WHEN NEW.object_type = 'Note' AND NEW.visibility = 'public' AND NEW.local = 1
      BEGIN
        DELETE FROM post_search WHERE object_id = OLD.id;
        INSERT INTO post_search(object_id, content, content_plaintext, actor_username)
        SELECT NEW.id, NEW.content, NEW.content_plaintext, actors.username
        FROM actors WHERE actors.id = NEW.actor_id;
      END
    SQL
    execute "DROP INDEX IF EXISTS #{INDEX}"
  end

  private

  # このデータベースに投稿と検索用の表があるときだけ扱う(マイグレーションは3つのデータベースすべてで実行される)
  def search_tables?
    table_exists?(:objects) && table_exists?(:post_search)
  end
end
