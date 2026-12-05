# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Actor do
  def remote_actor(name, domain, attributes = {})
    create(:actor, :remote, { username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                              inbox_url: "https://#{domain}/users/#{name}/inbox" }.merge(attributes))
  end

  describe '.find_handle' do
    it 'finds an account on another server whatever the case of the handle' do
      actor = remote_actor('Ren', 'far.example')

      expect(described_class.find_handle('ren', 'FAR.example')).to eq(actor)
      expect(described_class.find_handle('Ren', 'far.example')).to eq(actor)
    end

    it 'prefers the account written exactly as the handle' do
      remote_actor('REN', 'far.example')
      exact = remote_actor('ren', 'far.example', ap_id: 'https://far.example/users/ren2')

      expect(described_class.find_handle('ren', 'far.example')).to eq(exact)
    end

    it 'finds a local account by its name alone or with the domain of this server' do
      owner = create(:actor, username: 'Owner', local: true)

      expect(described_class.find_handle('owner')).to eq(owner)
      expect(described_class.find_handle('owner', Rails.application.config.activitypub.domain.upcase)).to eq(owner)
    end

    it 'does not take an account on another server for a local one' do
      remote_actor('ren', 'far.example')

      expect(described_class.find_handle('ren')).to be_nil
      expect(described_class.find_handle('ren', 'near.example')).to be_nil
    end
  end

  describe '.delivery_inboxes' do
    it 'does not load raw_data of the accounts whose shared inbox is recorded' do
      actor = remote_actor('mio', 'one.example', shared_inbox_url: 'https://one.example/inbox')
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') { |*, payload| queries << payload[:sql] }

      inboxes = described_class.delivery_inboxes(described_class.where(id: actor.id))

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(inboxes).to eq(['https://one.example/inbox'])
      expect(queries.grep(/raw_data/).join).not_to include('one.example')
      expect(queries.grep(/raw_data/)).to all(include('shared_inbox_url" IS NULL'))
    end
  end
end
