# frozen_string_literal: true

class InboxController < ApplicationController
  include ActivityPubInboxProcessing

  before_action :verify_content_type
  before_action :find_target_actor
  before_action :parse_activity_json
  before_action :skip_unknown_actor_activity
  before_action :verify_http_signature
  before_action :find_or_create_sender
  before_action :reject_blocked_sender

  def create
    Rails.logger.info "📥 Inbox: Received #{@activity['type']} from #{ActivityPubOrigin.value_or_id(@activity['actor'])}"
    process_inbox_activity
  end

  private

  # このinboxの持ち主
  def delivered_to_actor
    @target_actor
  end
end
