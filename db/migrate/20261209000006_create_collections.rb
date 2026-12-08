# frozen_string_literal: true

# 他サーバの人のコレクション(Mastodon 4.6のCollections、FEP-7aa9)のうち、このサーバのアカウントが同意して
# 載っているもの。APIでコレクションの形(Mastodonの REST::CollectionSerializer)を返すのに要る項目だけを持つ。
# 同意の記録(feature_authorizations)の collection_id が、どのコレクションへの同意かを指す
class CreateCollections < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:actors) && table_exists?(:feature_authorizations)

    create_collections_table unless table_exists?(:collections)
    return if column_exists?(:feature_authorizations, :collection_id)

    add_reference :feature_authorizations, :collection, foreign_key: true
  end

  def down
    return unless table_exists?(:feature_authorizations)

    remove_reference :feature_authorizations, :collection, foreign_key: true if column_exists?(:feature_authorizations, :collection_id)
    drop_table :collections, if_exists: true
  end

  private

  def create_collections_table
    create_table :collections do |t|
      t.references :account, null: false, foreign_key: { to_table: :actors }
      t.string :uri, null: false
      t.string :url
      t.string :name, null: false, default: ''
      t.text :description_html
      t.string :language
      t.boolean :sensitive, null: false, default: false
      t.boolean :discoverable, null: false, default: false
      t.string :tag_name
      t.timestamps
    end

    add_index :collections, :uri, unique: true
  end
end
