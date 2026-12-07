# frozen_string_literal: true

namespace :lists do
  desc 'Show list members the list owner does not follow'
  task unfollowed_members: :environment do
    memberships = ListMembership.without_follow.includes(:list, :actor).order(:list_id, :id)
    memberships.each { |membership| puts "#{membership.list.title}: #{membership.actor.acct}" }
    puts "List members without a follow: #{memberships.size}"
  end

  desc 'Remove list members the list owner does not follow'
  task remove_unfollowed_members: :environment do
    removed = ListMembership.where(id: ListMembership.without_follow.select(:id)).delete_all
    puts "Removed list members without a follow: #{removed}"
  end
end
