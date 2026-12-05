# frozen_string_literal: true

namespace :scheduled_statuses do
  desc 'Process due scheduled statuses'
  task process: :environment do
    puts 'Processing scheduled statuses...'

    published, failed = ScheduledStatus.publish_due!

    puts "Processed #{published} scheduled statuses"
    puts "Failed #{failed} scheduled statuses" if failed.positive?
  end
end
