# frozen_string_literal: true

module Api
  module V1
    class ConversationsController < Api::BaseController
      include ConversationSerializer
      include ApiPagination

      # show はMastodonに無い。一覧と同じ読み取りのスコープにする
      before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: %i[index show]
      before_action -> { doorkeeper_authorize! :write, :'write:conversations' }, only: %i[destroy read]
      before_action :require_user!
      before_action :set_conversation, only: %i[show destroy read]

      # GET /api/v1/conversations
      def index
        conversations = current_user.conversations
                                    .includes(:participants, :last_status)
                                    .recent
                                    .limit(limit_param)

        conversations = apply_collection_pagination(conversations, 'conversations')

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

      private

      def set_conversation
        @conversation = current_user.conversations.find_by(id: params[:id])
      end
    end
  end
end
