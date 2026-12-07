# frozen_string_literal: true

# 他サーバの人のコレクション(Mastodon 4.6のCollections、FEP-7aa9)に、このサーバのアカウントが
# 載ることへの同意の記録。同意の証明(FeatureAuthorization)の文書は、この記録から出す
# (Mastodonの collection_items のうち、他サーバのコレクションに載った自分の利用者の行にあたる)。
# item_uri は、コレクションの持ち主が載せたときに知らせてくる項目(FeaturedItem)のURI
class CreateFeatureAuthorizations < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:actors)
    return if table_exists?(:feature_authorizations)

    create_table :feature_authorizations do |t|
      t.references :actor, null: false, foreign_key: true, index: false
      t.references :collection_owner, null: false, foreign_key: { to_table: :actors }
      t.string :ap_id, null: false
      t.string :collection_uri, null: false
      t.string :request_uri
      t.string :item_uri
      t.timestamps
    end

    add_index :feature_authorizations, :ap_id, unique: true
    add_index :feature_authorizations, %i[actor_id collection_uri], unique: true
  end

  def down
    drop_table :feature_authorizations, if_exists: true
  end
end
