# frozen_string_literal: true

# 認可コードにPKCEのcode_challengeを記録する列。Doorkeeperはこの列があるときだけPKCEを確かめる
class AddPkceToOauthAccessGrants < ActiveRecord::Migration[8.0]
  def up
    return unless table_exists?(:oauth_access_grants)

    add_column :oauth_access_grants, :code_challenge, :string unless column_exists?(:oauth_access_grants, :code_challenge)
    return if column_exists?(:oauth_access_grants, :code_challenge_method)

    add_column :oauth_access_grants, :code_challenge_method, :string
  end

  def down
    return unless table_exists?(:oauth_access_grants)

    remove_column :oauth_access_grants, :code_challenge_method if column_exists?(:oauth_access_grants, :code_challenge_method)
    remove_column :oauth_access_grants, :code_challenge if column_exists?(:oauth_access_grants, :code_challenge)
  end
end
