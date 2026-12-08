# frozen_string_literal: true

module Api
  module V1
    # サーバから所有者へのお知らせ(Announcement)。Mastodonと同じく、既読のものも含めて古い順に返し、
    # dismiss で既読にする。お知らせはサーバの出来事から作るので、期間(starts_at・ends_at)・メンション・
    # 投稿・タグ・絵文字・リアクションは持たない。リアクションは、Mastodonでリアクションを止めたときと同じく
    # reactions_allowed を false にし、付ける・外す操作は断る(Announcements::ReactionsController)
    class AnnouncementsController < Api::BaseController
      before_action :doorkeeper_authorize!
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: [:dismiss]
      before_action :require_user!

      # GET /api/v1/announcements
      def index
        announcements = Announcement.published.chronological.to_a
        read_ids = current_user.announcement_dismissals.where(announcement_id: announcements.map(&:id))
                               .pluck(:announcement_id).to_set
        render json: announcements.map { |announcement| serialized_announcement(announcement, read_ids) }
      end

      # POST /api/v1/announcements/:id/dismiss
      def dismiss
        announcement = Announcement.published.find(params.expect(:id))
        AnnouncementDismissal.create_or_find_by!(announcement: announcement, actor: current_user)
        render_empty
      end

      private

      def serialized_announcement(announcement, read_ids)
        {
          id: announcement.id.to_s,
          content: announcement.content,
          starts_at: announcement.starts_at&.iso8601,
          ends_at: announcement.ends_at&.iso8601,
          all_day: announcement.all_day,
          published_at: announcement.published_at&.iso8601,
          updated_at: announcement.updated_at.iso8601,
          reactions_allowed: false,
          read: read_ids.include?(announcement.id),
          mentions: [],
          statuses: [],
          tags: [],
          emojis: [],
          reactions: []
        }
      end
    end
  end
end
