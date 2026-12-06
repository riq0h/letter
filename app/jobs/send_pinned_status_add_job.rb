# frozen_string_literal: true

class SendPinnedStatusAddJob < ApplicationJob
  ACTIVITY_TYPE = 'Add'

  include PinnedStatusAnnouncement
end
