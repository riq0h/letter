# frozen_string_literal: true

class AddObjectsActorTypePublishedIndex < ActiveRecord::Migration[8.0]
  def up
    # アカウントの last_status_at 算出用。ActivityPubObject.last_published_at_by_actor が
    #   SELECT MAX(published_at) FROM objects WHERE actor_id = ? AND object_type = ?
    # を、この索引の端の1件だけ読んで求める(INDEXED BY で名指ししている)。
    # SQLiteが端の1件で終えるのは GROUP BY の無い単独の MAX のときだけで、
    # GROUP BY actor_id でまとめると、索引だけで済んでも各アクターの全投稿ぶんの項目を読む。
    add_index :objects, %i[actor_id object_type published_at],
              name: 'idx_objects_actor_type_published', if_not_exists: true

    execute('ANALYZE objects')
  end

  def down
    remove_index :objects, name: 'idx_objects_actor_type_published', if_exists: true
  end
end
