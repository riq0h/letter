# frozen_string_literal: true

module Api
  module V1
    class PollsController < Api::BaseController
      include PollSerializer
      include ActivityDeliveryHelper

      before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: [:show]
      before_action -> { doorkeeper_authorize! :write, :'write:statuses' }, only: [:vote]
      before_action :require_user!
      before_action :set_poll, only: %i[show vote]
      before_action :refresh_poll, only: :show

      # GET /api/v1/polls/:id
      def show
        render json: serialize_poll_with_actor(@poll, current_user)
      end

      # POST /api/v1/polls/:id/votes
      def vote
        choices = parse_vote_choices
        first_vote = !@poll.voted_by?(current_user)

        if @poll.vote_for!(current_user, choices)
          if @poll.remote_poll?
            send_vote_activities(choices)
            # 締め切った後の確認は、はじめて票を入れたときに1回だけ予約する
            @poll.schedule_final_check if first_vote
          else
            @poll.distribute_tallies_later
          end
          render json: serialize_poll_with_actor(@poll, current_user)
        else
          render_invalid_action('Invalid vote or poll expired')
        end
      end

      private

      def set_poll
        @poll = Poll.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render_not_found('Poll')
      end

      # 取得から時間がたった他サーバの投票は、元のサーバから取り直す(Mastodonの refresh_poll と同じ条件)。
      # 取り直しはジョブで行い、この応答は待たない。新しい票数は、次に表示したときに出る
      def refresh_poll
        @poll.refresh_later(current_user)
      end

      def parse_vote_choices
        choices = params[:choices]
        return [] unless choices.is_a?(Array)

        choices.map(&:to_i).select { |choice| choice >= 0 }
      end

      # リモート投票にVoteアクティビティを送信
      def send_vote_activities(choices)
        target_inbox = @poll.object.actor.inbox_url
        return if target_inbox.blank?

        choices.each do |choice_index|
          activity = Activity.create!(
            ap_id: ApIdGeneration.generate_ap_id,
            activity_type: 'Create',
            actor: current_user,
            target_ap_id: @poll.object.ap_id,
            published_at: Time.current,
            local: true,
            processed: true,
            raw_data: { vote_choice: choice_index, vote_name: @poll.option_titles[choice_index] }.to_json
          )

          enqueue_send_activity(activity, [target_inbox])
        end
      rescue StandardError => e
        Rails.logger.error "Failed to send vote activities: #{e.message}"
      end
    end
  end
end
