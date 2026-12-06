# frozen_string_literal: true

module PollSerializer
  extend ActiveSupport::Concern

  private

  # 基本的なPollデータをシリアライズ
  def serialize_poll_base(poll)
    return nil if poll.blank?

    poll.to_mastodon_api
  end

  # 現在のアクターの投票情報を含むPollデータをシリアライズ。作者には voted を true にする
  # (MastodonのPoll#voted?と同じ。クライアントは投票のボタンを出さずに結果を見せる)
  def serialize_poll_with_actor(poll, actor = nil)
    return nil if poll.blank?

    result = poll.to_mastodon_api

    if actor
      own_votes = poll.actor_choices(actor)
      result[:voted] = poll.authored_by?(actor) || own_votes.any?
      result[:own_votes] = own_votes
    end

    result
  end
end
