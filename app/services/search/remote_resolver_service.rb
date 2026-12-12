# frozen_string_literal: true

require_relative '../concerns/actor_attachment_processing'
require_relative '../../controllers/concerns/activity_pub_visibility_helper'

module Search
  class RemoteResolverService
    include ActivityPubVisibilityHelper
    include ActivityPubHelper
    include ActivityPubUtilityHelpers

    def initialize
      @web_finger_service = WebFingerService.new
    end

    # user@domain の表記(WebFinger)か、アカウントのURLから、他サーバのアカウントを取得する。
    # ハンドルを失ったアカウントの表記(<id>@handle.invalid)は、問い合わせる先が無いので引かない
    def resolve_remote_account(query)
      return resolve_remote_url(query, only: :account) if url_query?(query)

      identifier = AccountIdentifier.parse_handle(query)
      return nil if identifier.nil? || identifier.domain.to_s.casecmp?(Actor::INVALID_HANDLE_DOMAIN)

      begin
        actor_data = @web_finger_service.fetch_actor_data(identifier.to_s)
        return nil unless actor_data

        create_actor_from_data(actor_data)
      rescue StandardError => e
        Rails.logger.warn "リモートアカウント解決エラー: #{e.message}"
        nil
      end
    end

    # URLを取得し、文書の種類に応じてアカウント(Actor)か投稿(ActivityPubObject)を返す
    # (MastodonのResolveURLServiceと同じ)。プロフィールのURL(/@name)のように文書のidと違うURLでもよい。
    # Webページを返すURLでも、そのページがActivityPubの文書を示していれば、その文書を使う。
    # 最初からこのサーバのアカウントで署名して取る(MastodonのFetchResourceServiceと同じ)。
    # 署名なしにはWebページを返すサーバの投稿も1回で取れ、ふつうのWebページも1回の取得で終わる。
    # only: に :account か :status を渡すと、その種類の文書だけを保存して返す
    def resolve_remote_url(url, only: nil, fetch_quote: true)
      return nil unless url_query?(url)

      url = AccountIdentifier.downcase_url_scheme(url)
      begin
        known = known_resource(url)
        return permitted_resource(known, only) if known

        data = ActivityPubHttpClient.fetch_verified(url, signing_actor: Actor.find_by(local: true), follow_alternate: true)
        return nil unless data.is_a?(Hash) && data['id'].is_a?(String)

        if ActorFetcher.actor_type?(data['type'])
          create_actor_from_data(data) unless only == :status
        elsif only != :account
          ActivityPubObject.find_by(ap_id: data['id']) || create_remote_object(data, fetch_quote: fetch_quote)
        end
      rescue StandardError => e
        Rails.logger.warn "リモートURL解決エラー: #{e.message}"
        nil
      end
    end

    # fetch_quote: false のときは、取得した投稿が引用している未知の投稿を取りに行かない
    # temporary_failure: true なら、相手のサーバの一時的な不調で取得できなかったときに
    # ActivityPubHttpClient::TemporaryFailure を上げる(時間を置いて取り直すジョブが使う)
    def resolve_remote_status(url, fetch_quote: true, temporary_failure: false)
      return nil unless url_query?(url)

      url = AccountIdentifier.downcase_url_scheme(url)
      begin
        response = temporary_failure ? ActivityPubHttpClient.fetch_verified!(url) : fetch_activitypub_object(url)
        return nil unless response

        activitypub_id = response['id']
        return nil unless activitypub_id

        existing_object = ActivityPubObject.find_by(ap_id: activitypub_id)
        return existing_object if existing_object

        create_remote_object(response, fetch_quote: fetch_quote)
      rescue ActivityPubHttpClient::TemporaryFailure
        raise
      rescue StandardError => e
        Rails.logger.warn "リモート投稿解決エラー: #{e.message}"
        nil
      end
    end

    # ピン留めの投稿を取得して保存する。作者(attributedTo)が expected_actor_uri の投稿だけを保存する。
    # 作者のアクターを取りに行く前に確かめるので、他人の投稿を載せたコレクションからアクターは作られない
    # (Mastodon の expected_actor_uri と同じ)
    def resolve_remote_status_for_pinned(url, expected_actor_uri:)
      return nil unless url_query?(url)

      url = AccountIdentifier.downcase_url_scheme(url)
      begin
        response = fetch_activitypub_object(url)
        return nil unless response

        activitypub_id = response['id']
        return nil unless activitypub_id

        existing_object = ActivityPubObject.find_by(ap_id: activitypub_id)
        return existing_object if existing_object
        return nil unless pinnable_document?(response, expected_actor_uri)

        create_remote_object(response, is_pinned_only: true)
      rescue StandardError => e
        Rails.logger.warn "ピン留め投稿解決エラー: #{e.message}"
        nil
      end
    end

    # すでに取得して名義を確かめた投稿の文書を保存する(スレッドの返信の取り込みで使う)
    def import_fetched_status(data)
      create_remote_object(data)
    end

    private

    # 文書のidとして知っているアカウントか投稿
    def known_resource(url)
      Actor.find_by(ap_id: url) || ActivityPubObject.find_by(ap_id: url)
    end

    def permitted_resource(resource, only)
      return resource if only.nil?

      resource if resource.is_a?(only == :account ? Actor : ActivityPubObject)
    end

    # 作者が expected_actor_uri で、DM でない文書か(DM はピン留めにしないので、保存もしない)
    def pinnable_document?(data, expected_actor_uri)
      author = ActivityPubOrigin.value_or_id(data['attributedTo'])
      unless author == expected_actor_uri
        Rails.logger.warn "🛡️ Ignored pinned post not by #{expected_actor_uri}: #{data['id']} (attributedTo #{author.inspect})"
        return false
      end

      determine_visibility(data) != 'direct'
    end

    # 取得したアカウントの文書を保存する。既に知っているアカウントなら、文書が名乗るハンドルが変わっていれば
    # WebFingerで確かめて改名する(新しい名前での検索・メンションで、今の名前のアカウントを返す)
    def create_actor_from_data(data)
      existing_actor = Actor.find_by(ap_id: data['id'])
      return RemoteActorRecorder.renamed(existing_actor, data) if existing_actor
      return nil unless ActorFetcher.actor_type?(data['type'])

      actor_fetcher = ActorFetcher.new
      actor_fetcher.create_actor_from_data(data['id'], data)
    rescue ActivityPub::ActorFetchError => e
      # アカウントとして保存できない文書だった(相手のサーバの事情)
      Rails.logger.warn "⚠️ アクター作成エラー: #{e.message}"
      nil
    rescue StandardError => e
      Rails.logger.error "❌ アクター作成エラー: #{e.class}: #{e.message}"
      nil
    end

    # 取得した投稿を保存する。保存するものは、受信した投稿(Create)と同じ(RemoteStatusImporter)。
    # fetch_quote: false のときは、取得した投稿が引用している未知の投稿を取りに行かない
    def create_remote_object(data, is_pinned_only: false, fetch_quote: false)
      return nil unless RemoteObjectConversion.acceptable?(data['type'])
      return nil unless origin_consistent?(data)

      actor = resolve_actor_for_object(data)
      return nil unless actor

      RemoteStatusImporter.new(data, actor, pinned_only: is_pinned_only).import!(fetch_quote: fetch_quote)
    rescue ActiveRecord::RecordNotUnique
      # レースコンディション: 並行処理で同じap_idのオブジェクトが既に作成された場合
      ActivityPubObject.find_by(ap_id: data['id'])
    rescue ActiveRecord::RecordInvalid => e
      # 同じap_idが先に保存された場合のほか、文書の中身が保存できない場合もあるので記録しておく
      Rails.logger.warn "⚠️ Could not save fetched object #{data['id']}: #{e.record.errors.full_messages.join(', ')}"
      ActivityPubObject.find_by(ap_id: data['id'])
    rescue StandardError => e
      Rails.logger.error "リモートオブジェクト作成エラー: #{e.class}: #{e.message}"
      Rails.logger.error e.backtrace.first(5).join("\n")
      nil
    end

    # 投稿のidと作者(attributedTo)が同じホストにあることを確認する。
    # 他サーバの人の名義をかたった文書を、その人の投稿として保存しないため
    def origin_consistent?(data)
      author = ActivityPubOrigin.value_or_id(data['attributedTo'])
      return true if author && ActivityPubOrigin.same_host?(data['id'], author)

      Rails.logger.warn "🛡️ Rejected object whose author is on another host: #{data['id']} (attributedTo #{author.inspect})"
      false
    end

    def resolve_actor_for_object(data)
      actor_uri = ActivityPubOrigin.value_or_id(data['attributedTo'])
      actor = Actor.find_by(ap_id: actor_uri)

      unless actor
        actor_fetcher = ActorFetcher.new
        actor = actor_fetcher.fetch_and_create(actor_uri)
      end

      actor
    end

    def url_query?(query)
      AccountIdentifier.url_query?(query)
    end
  end
end
