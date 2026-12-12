# frozen_string_literal: true

# このサーバの絵文字だけを、ショートコードの順に読む索引を足す。
#
# 絵文字の一覧(GET /api/v1/custom_emojis)は、このサーバの絵文字をショートコードの順に返す。
# (shortcode, domain) の一意索引だけでは、ショートコードの順に並べるために、他サーバの絵文字を含む索引を
# 全部読んで domain IS NULL の行を探す。他サーバの絵文字は受け取るたびに増えるので、
# このサーバの絵文字だけの部分索引にし、他サーバの絵文字がいくつあっても読む量が変わらないようにする
class AddLocalShortcodeIndexToCustomEmojis < ActiveRecord::Migration[8.0]
  INDEX_NAME = 'idx_custom_emojis_local_shortcode'

  # このデータベースに表があるときだけ扱う(マイグレーションは3つのデータベースすべてで実行される)
  def up
    return unless table_exists?(:custom_emojis)

    add_index :custom_emojis, :shortcode, name: INDEX_NAME, where: 'domain IS NULL' unless index_name_exists?(:custom_emojis, INDEX_NAME)
    # 足した索引の統計を取る。統計が無いと、このサーバの絵文字を数える問い合わせ(設定の画面の件数など)が
    # 新しい索引ではなく一意索引を全部読む
    execute('ANALYZE custom_emojis')
  end

  def down
    return unless table_exists?(:custom_emojis)

    remove_index :custom_emojis, name: INDEX_NAME if index_name_exists?(:custom_emojis, INDEX_NAME)
  end
end
