# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261208000002_add_image_descriptions_to_actors.rb')

RSpec.describe AddImageDescriptionsToActors do
  let(:connection) { ActiveRecord::Base.connection }
  let(:search_triggers) { %w[actors_search_insert actors_search_update actors_search_delete] }

  def migrate(direction)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(connection, direction)
  end

  def trigger_names
    connection.select_values("SELECT name FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'actors'")
  end

  def searchable?(name)
    connection.select_value(
      "SELECT COUNT(*) FROM actor_search WHERE actor_search MATCH #{connection.quote("display_name:#{name}")}"
    ).positive?
  end

  after { Actor.reset_column_information }

  it 'keeps the account search triggers when rolled back and applied again' do
    expect(trigger_names).to include(*search_triggers)

    migrate(:down)
    expect(connection.column_exists?(:actors, :avatar_description)).to be(false)
    expect(connection.column_exists?(:actors, :header_description)).to be(false)
    expect(trigger_names).to include(*search_triggers)

    2.times { migrate(:up) }
    Actor.reset_column_information
    expect(connection.column_exists?(:actors, :avatar_description)).to be(true)
    expect(trigger_names).to include(*search_triggers)

    actor = create(:actor, display_name: 'Rollbackname')
    expect(searchable?('Rollbackname')).to be(true)
    expect(actor.reload.avatar_description).to eq('')
  end
end
