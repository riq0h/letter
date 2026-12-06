# frozen_string_literal: true

module LetterManager
  # このサーバのアカウント(ローカルアカウント)の操作。管理ツールが Rails の中で呼ぶ。
  # letter は1人で使うサーバで、ホームのタイムライン・署名付きの取得などは、このサーバのアカウントを
  # 1つとみなして動く。そのため、アカウントは1つだけ作れる
  module Accounts
    # 管理ツールで作るアクセストークンのアプリと権限
    TOKEN_APP_PREFIX = 'letter_client_'
    TOKEN_SCOPES = 'read write follow push'

    module_function

    def list
      { 'accounts' => Actor.local.order(:created_at, :id).map { |actor| summary(actor) } }
    end

    def exists(username)
      { 'exists' => Actor.local.exists?(username: username.to_s) }
    end

    # アカウントを作る。すでにこのサーバのアカウントがあれば作らない
    def create(username:, password:, display_name: '', note: '')
      existing = Actor.local.order(:created_at, :id).first
      return { 'status' => 'limit', 'account' => summary(existing) } if existing

      actor = Actor.new(username: username, password: password, display_name: display_name, note: note,
                        local: true, discoverable: true, manually_approves_followers: false)
      return { 'status' => 'invalid', 'errors' => actor.errors.full_messages } unless actor.save

      { 'status' => 'created', 'account' => summary(actor) }
    end

    # パスワードを変える。Web のログインはモデルが終わらせる(Actor の after_update)
    def change_password(username:, password:)
      actor = Actor.local.find_by(username: username.to_s)
      return { 'status' => 'not_found' } unless actor

      actor.password = password
      return { 'status' => 'invalid', 'errors' => actor.errors.full_messages } unless actor.save

      { 'status' => 'changed' }
    end

    # アクセストークンをまとめて失効させ、プッシュ通知の購読を消す
    def revoke_access(username)
      actor = Actor.local.find_by(username: username.to_s)
      return { 'status' => 'not_found' } unless actor

      { 'status' => 'revoked', 'count' => actor.revoke_access! }
    end

    # 削除の確認に見せる内容。指定(ユーザ名、または数字だけならID)から、このサーバのアカウントだけを探す
    def deletion_target(identifier)
      actor = LocalAccountDeletionService.find_account(identifier)
      return { 'status' => 'not_found', 'accounts' => list['accounts'] } unless actor

      details = {
        'statuses_count' => ActivityPubObject.where(actor_id: actor.id, object_type: 'Note').count,
        'following_count' => Follow.where(actor_id: actor.id).count,
        'followers_count' => Follow.where(target_actor_id: actor.id).count
      }
      { 'status' => 'found', 'account' => summary(actor).merge(details) }
    end

    # 投稿や関係ごと消し、フォロワーなどのサーバにアカウントの削除を送る(LocalAccountDeletionService)
    def delete(id)
      actor = Actor.local.find_by(id: id)
      return { 'status' => 'not_found' } unless actor

      result = LocalAccountDeletionService.new(actor).call
      { 'status' => 'deleted', 'username' => result.username, 'inbox_count' => result.inbox_count,
        'remaining' => Actor.local.count }
    end

    # API を使うためのアクセストークン。管理ツールで作ったものが有効なら、それを返す
    def oauth_token(username)
      actor = Actor.local.find_by(username: username.to_s)
      return { 'status' => 'not_found', 'accounts' => list['accounts'] } unless actor

      app = Doorkeeper::Application.find_by(uid: "#{TOKEN_APP_PREFIX}#{actor.username}")
      token = app && Doorkeeper::AccessToken.find_by(application: app, resource_owner_id: actor.id, revoked_at: nil)
      status = token ? 'exists' : 'created'
      unless token
        app ||= Doorkeeper::Application.create!(uid: "#{TOKEN_APP_PREFIX}#{actor.username}",
                                                name: "letter API Client (#{actor.username})",
                                                redirect_uri: 'urn:ietf:wg:oauth:2.0:oob', scopes: TOKEN_SCOPES)
        token = Doorkeeper::AccessToken.create!(application: app, resource_owner_id: actor.id, scopes: TOKEN_SCOPES)
      end

      { 'status' => status, 'app_name' => app.name, 'client_id' => app.uid, 'client_secret' => app.secret,
        'token' => token.token, 'scopes' => token.scopes.to_s, 'username' => actor.username,
        'created_at' => token.created_at.strftime('%Y-%m-%d %H:%M:%S'),
        'base_url' => Rails.application.config.activitypub.base_url }
    end

    def summary(actor)
      {
        'id' => actor.id,
        'username' => actor.username,
        'display_name' => actor.display_name.to_s,
        'acct' => "#{actor.username}@#{Rails.application.config.activitypub.domain}",
        'ap_id' => actor.ap_id,
        'created_at' => actor.created_at&.strftime('%Y-%m-%d %H:%M')
      }
    end
  end
end
