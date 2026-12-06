# frozen_string_literal: true

class SharedInboxesController < ApplicationController
  include ActivityPubInboxProcessing

  before_action :verify_content_type
  before_action :parse_activity_json
  before_action :skip_unknown_actor_activity
  before_action :verify_http_signature
  before_action :find_or_create_sender
  before_action :find_target_actor
  before_action :check_if_forwarded_author_blocked

  def create
    process_inbox_activity
  end

  private

  # 転送・リレー経由の活動は宛先のユーザが決まらないので、こちらのユーザのだれかが作者(アカウントか
  # ドメイン)をブロックしていれば捨てる。確かめ方は個人のinboxと同じ。転送したサーバやリレーが
  # 配送の失敗と数えないよう、Mastodonと同じく202で受けてから捨てる
  def check_if_forwarded_author_blocked
    return unless forwarded_activity?
    return unless Actor.local.any? { |user| author_blocked_by?(user) }

    Rails.logger.info "🚫 Dropped #{@activity['type']} by blocked author #{ActivityPubOrigin.value_or_id(@activity['actor'])} " \
                      "(forwarded by #{@forwarded_by}) via shared inbox"
    head :accepted
  end

  def find_target_actor
    # Follow/Accept/Reject/Block活動の場合、対象アクターを特定
    case @activity['type']
    when 'Follow', 'Accept', 'Reject', 'Block'
      target_uri = extract_target_actor_uri
      @target_actor = Actor.find_by(ap_id: target_uri) if target_uri
    end
  end

  def extract_target_actor_uri
    case @activity['type']
    when 'Follow', 'Block'
      ActivityPubOrigin.value_or_id(@activity['object'])
    when 'Accept', 'Reject'
      # Accept/Rejectの場合、objectの中のFollowのobjectが対象アクター
      follow_activity = @activity['object']
      follow_activity.is_a?(Hash) ? ActivityPubOrigin.value_or_id(follow_activity['object']) : nil
    end
  end

  # 宛先のアクターが分かる活動(Follow・Accept・Reject・Block)は、その人が送り主をブロックしていれば受け取らない
  def dispatch_activity
    reject_blocked_sender
    super unless performed?
  end

  # 共有のinboxには持ち主がいない
  def delivered_to_actor
    nil
  end
end
