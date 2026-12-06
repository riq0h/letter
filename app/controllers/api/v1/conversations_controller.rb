# frozen_string_literal: true

module Api
  module V1
    class ConversationsController < Api::BaseController
      include ConversationSerializer
      include ApiPagination

      # show はMastodonに無い。一覧と同じ読み取りのスコープにする
      before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: %i[index show]
      before_action -> { doorkeeper_authorize! :write, :'write:conversations' }, only: %i[destroy read unread]
      before_action :require_user!
      before_action :set_conversation, only: %i[show destroy read unread]
      after_action :insert_pagination_headers, only: [:index]

      # GET /api/v1/conversations
      def index
        # 最後のメッセージの新しい順に並べ、そのIDでページングする(Mastodonの AccountConversation.to_a_paginated_by_id と同じ)
        conversations = paginate_by_id(current_user.conversations.includes(:participants, :last_status),
                                       column: Conversation.arel_table[:last_status_id])
        @pagination_ids = conversations.filter_map(&:last_status_id)

        render json: conversations.map { |conversation| serialized_conversation(conversation) }
      end

      # GET /api/v1/conversations/:id
      def show
        return render_not_found('Conversation') unless @conversation

        render json: serialized_conversation(@conversation)
      end

      # DELETE /api/v1/conversations/:id
      def destroy
        return render_not_found('Conversation') unless @conversation

        @conversation.destroy
        render json: {}, status: :ok
      end

      # POST /api/v1/conversations/:id/read
      def read
        return render_not_found('Conversation') unless @conversation

        @conversation.mark_as_read!
        render json: serialized_conversation(@conversation)
      end

      # POST /api/v1/conversations/:id/unread
      # 会話を未読に戻す(Mastodonと同じ)
      def unread
        return render_not_found('Conversation') unless @conversation

        @conversation.mark_as_unread!
        render json: serialized_conversation(@conversation)
      end

      private

      def set_conversation
        @conversation = current_user.conversations.find_by(id: params[:id])
      end
    end
  end
end
