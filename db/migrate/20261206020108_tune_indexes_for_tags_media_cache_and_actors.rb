# frozen_string_literal: true

# 問い合わせに合った索引を足し、ほかの索引の先頭列と重なる索引・どこからも使わない索引を消す。
#
# 足す索引:
# - object_tags(tag_id, object_id): タグのタイムラインを、タグの行を投稿のIDの新しい順にたどって読む
# - object_tags(tag_id, created_at): タグごとの当日の利用者数の集計(TagUsageHistory.record_usage)
# - object_tags(created_at): 直近に付いたタグからのトレンドの集計
# - media_attachments(updated_at) WHERE processing_status = 'cached': 毎時の掃除(CacheCleanupJob)が
#   保持期間を過ぎたキャッシュ済みのメディアを探す
#
# 消す索引:
# - object_tags(tag_id)、actors(username)、actors(local): 複数列の索引の先頭列と同じ。
#   1列だけの索引があると、プランナが複数列の索引の代わりに選ぶことがある
# - activities(published_at)、(processed)、(activity_type, processed, created_at): 使う問い合わせが無い
class TuneIndexesForTagsMediaCacheAndActors < ActiveRecord::Migration[8.0]
  ADDED = [
    [:object_tags, %i[tag_id object_id], { name: 'index_object_tags_on_tag_id_and_object_id' }],
    [:object_tags, %i[tag_id created_at], { name: 'index_object_tags_on_tag_id_and_created_at' }],
    [:object_tags, %i[created_at], { name: 'index_object_tags_on_created_at' }],
    [:media_attachments, %i[updated_at],
     { name: 'idx_media_attachments_cached_updated_at', where: "processing_status = 'cached'" }]
  ].freeze

  REMOVED = [
    [:object_tags, %i[tag_id], { name: 'index_object_tags_on_tag_id' }],
    [:actors, %i[username], { name: 'index_actors_on_username' }],
    [:actors, %i[local], { name: 'index_actors_on_local' }],
    [:activities, %i[published_at], { name: 'index_activities_on_published_at' }],
    [:activities, %i[processed], { name: 'index_activities_on_processed' }],
    [:activities, %i[activity_type processed created_at],
     { name: 'index_activities_on_activity_type_processed_created_at' }]
  ].freeze

  def up
    ensure_indexes(ADDED)
    drop_indexes(REMOVED)
    analyze(ADDED)
  end

  def down
    ensure_indexes(REMOVED)
    drop_indexes(ADDED)
  end

  private

  # このデータベースに表があるときだけ扱う(マイグレーションは3つのデータベースすべてで実行される)
  def ensure_indexes(definitions)
    definitions.each do |table, columns, options|
      next unless table_exists?(table)
      next if index_name_exists?(table, options[:name])

      add_index table, columns, **options
    end
  end

  def drop_indexes(definitions)
    definitions.each do |table, _columns, options|
      next unless table_exists?(table)

      remove_index table, name: options[:name] if index_name_exists?(table, options[:name])
    end
  end

  # 足した索引の統計を取る。統計が無いと、プランナが新しい索引を選ばないことがある
  def analyze(definitions)
    definitions.map(&:first).uniq.each do |table|
      execute("ANALYZE #{quote_table_name(table)}") if table_exists?(table)
    end
  end
end
