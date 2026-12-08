# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261209000008_add_author_actors_to_link_previews.rb')

# 起動時に3つのデータベースで流れるので、表の無いデータベースでは何もせず、何度流しても、取り消してもよい
RSpec.describe AddAuthorActorsToLinkPreviews do
  let(:connection) { ActiveRecord::Base.connection }

  def migrate(direction, on: connection)
    migration = described_class.new
    migration.verbose = false
    migration.exec_migration(on, direction)
  end

  after do
    migrate(:up)
    LinkPreview.reset_column_information
  end

  it 'can be rolled back and applied again, keeping the previews that existed' do
    preview = LinkPreview.create!(url: 'https://blog.example/a', title: 'A', author_name: 'Hana')

    migrate(:down)
    expect(connection.column_exists?(:link_previews, :author_actor_id)).to be false
    expect(connection.column_exists?(:link_previews, :unverified_author_actor_id)).to be false

    2.times { migrate(:up) }
    LinkPreview.reset_column_information
    expect(connection.index_exists?(:link_previews, :author_actor_id, name: 'index_link_previews_on_author_actor_id')).to be true
    expect(LinkPreview.find(preview.id)).to have_attributes(title: 'A', author_name: 'Hana', author_actor_id: nil)
  end

  it 'does nothing on a database without the table' do
    database = SQLite3::Database.new(':memory:')
    other = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(database, nil, {}, { adapter: 'sqlite3', database: ':memory:' })

    expect { migrate(:up, on: other) }.not_to raise_error
    expect { migrate(:down, on: other) }.not_to raise_error
  end
end
