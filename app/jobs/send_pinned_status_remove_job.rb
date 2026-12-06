# frozen_string_literal: true

class SendPinnedStatusRemoveJob < ApplicationJob
  ACTIVITY_TYPE = 'Remove'

  include PinnedStatusAnnouncement
end
