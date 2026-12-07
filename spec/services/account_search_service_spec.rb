# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountSearchService do
  subject(:service) { described_class.new(viewer, remote_resolver: remote_resolver) }

  let(:viewer) { create(:actor, username: 'owner', display_name: 'Owner') }
  let(:remote_resolver) { instance_double(Search::RemoteResolverService, resolve_remote_account: nil) }

  def remote(username, domain, display_name: 'Someone', **attrs)
    create(:actor, :remote, username: username, domain: domain, display_name: display_name,
                            ap_id: "https://#{domain}/users/#{username}", **attrs)
  end

  def follow(target)
    create(:follow, actor: viewer, target_actor: target, accepted: true)
  end

  def handles(query, **)
    service.call(query, **).map(&:acct)
  end

  describe 'known remote accounts' do
    it 'finds remote accounts by the beginning of the username' do
      remote('alice', 'remote.example')
      remote('bob', 'remote.example')

      expect(handles('ali')).to eq(['alice@remote.example'])
    end

    it 'ignores a leading @ and letter case' do
      remote('Alice', 'remote.example')

      expect(handles('@aLI')).to eq(['Alice@remote.example'])
    end

    it 'finds accounts by the beginning of the display name and of the domain' do
      remote('u1', 'remote.example', display_name: 'Tanaka Hanako')
      remote('u2', 'tanaka.example', display_name: 'Someone')
      remote('u3', 'other.example', display_name: 'Nobody')

      expect(handles('tanaka')).to contain_exactly('u1@remote.example', 'u2@tanaka.example')
    end

    it 'finds a known account written as user@domain without resolving' do
      remote('alice', 'remote.example')
      remote('alice', 'elsewhere.example')

      expect(handles('alice@remote.example')).to eq(['alice@remote.example'])
      expect(handles('@alice@remote.example')).to eq(['alice@remote.example'])
      expect(remote_resolver).not_to have_received(:resolve_remote_account)
    end

    it 'completes a domain that is written halfway' do
      remote('alice', 'remote.example')
      remote('alice', 'elsewhere.example')
      remote('alicia', 'remote.example')

      expect(handles('alice@rem')).to eq(['alice@remote.example'])
      expect(handles('alice@')).to contain_exactly('alice@remote.example', 'alice@elsewhere.example')
    end

    it 'treats user@this-server as the local account' do
      remote('owner', 'remote.example')

      expect(service.call("owner@#{Rails.application.config.activitypub.domain}")).to eq([viewer])
    end

    it 'does not treat % and _ as wildcards' do
      follow(remote('rin_k', 'remote.example'))
      follow(remote('rinxk', 'remote.example'))

      expect(handles('rin_')).to eq(['rin_k@remote.example'])
    end

    it 'ignores NUL characters in the word' do
      remote('alice', 'remote.example')

      expect(handles("ali\u0000ce")).to eq(['alice@remote.example'])
    end

    it 'still finds accounts by the beginning of the name when the search table is missing' do
      remote('alice', 'remote.example')
      remote('malice', 'remote.example')
      viewer
      ActiveRecord::Base.connection.execute('DROP TABLE actor_search')

      expect(handles('ali')).to eq(['alice@remote.example'])
    end

    it 'leaves out suspended accounts' do
      remote('alice', 'remote.example', suspended: true)

      expect(handles('ali')).to be_empty
      expect(handles('alice@remote.example')).to be_empty
    end
  end

  describe 'ordering' do
    it 'puts followed accounts first, then followers, then the others' do
      remote('alice', 'a.example')
      follower = remote('alicia', 'b.example')
      create(:follow, actor: follower, target_actor: viewer, accepted: true)
      follow(remote('alison', 'c.example'))

      expect(handles('ali')).to eq(['alison@c.example', 'alicia@b.example', 'alice@a.example'])
    end

    it 'puts an exact username before longer ones' do
      remote('alicia', 'a.example')
      remote('ali', 'b.example')

      expect(handles('ali')).to eq(['ali@b.example', 'alicia@a.example'])
    end

    it 'puts followed accounts before the others when matching the middle of a name' do
      remote('daria', 'a.example', display_name: 'Someone')
      follow(remote('maria', 'b.example', display_name: 'Santa Maria'))

      expect(handles('ari')).to eq(['maria@b.example', 'daria@a.example'])
    end
  end

  describe 'more followed matches than the limit' do
    before do
      %w[akita bata cuta data].each { |name| follow(remote(name, 'remote.example', display_name: 'Someone')) }
      follow(remote('utako', 'remote.example', display_name: 'Tanaka'))
      follow(remote('taro', 'remote.example', display_name: 'Someone'))
      follow(remote('ta', 'remote.example', display_name: 'Someone'))
      %w[tabata tachi tada].each { |name| remote(name, 'other.example', display_name: "Tab #{name}") }
    end

    it 'keeps the exact and beginning matches' do
      expect(handles('ta', limit: 3)).to eq(['ta@remote.example', 'taro@remote.example', 'utako@remote.example'])
      expect(handles('ta', limit: 2, following: true)).to eq(['ta@remote.example', 'taro@remote.example'])
    end
  end

  describe 'limit, offset and following' do
    before { %w[ali alice alicia alison].each { |name| remote(name, 'remote.example') } }

    it 'returns at most limit accounts and continues from offset' do
      expect(handles('ali', limit: 2)).to eq(['ali@remote.example', 'alice@remote.example'])
      expect(handles('ali', limit: 2, offset: 2)).to eq(['alicia@remote.example', 'alison@remote.example'])
    end

    it 'returns only followed accounts when following is set' do
      follow(Actor.find_by(username: 'alison'))

      expect(handles('ali', following: true)).to eq(['alison@remote.example'])
      expect(handles('alice@remote.example', following: true)).to be_empty
    end

    it 'returns nothing beyond the largest offset' do
      allow(Actor).to receive(:where).and_call_original

      expect(handles('ali', limit: 2, offset: described_class::MAX_OFFSET + 1)).to be_empty
      expect(Actor).not_to have_received(:where)
    end

    it 'clamps the limit' do
      expect(described_class.clamp_limit(nil)).to eq(40)
      expect(described_class.clamp_limit('0')).to eq(40)
      expect(described_class.clamp_limit('-5')).to eq(5)
      expect(described_class.clamp_limit('1000')).to eq(160)
    end
  end

  describe 'resolve' do
    it 'asks the other server only for an unknown user@domain' do
      fetched = remote('carol', 'far.example')
      allow(Actor).to receive(:find_handle).and_call_original
      allow(Actor).to receive(:find_handle).with('carol', 'far.example').and_return(nil)
      allow(remote_resolver).to receive(:resolve_remote_account).with('carol@far.example').and_return(fetched)

      expect(service.call('@carol@far.example', resolve: true).first).to eq(fetched)
    end

    it 'does not ask for a known account' do
      remote('alice', 'remote.example')

      service.call('alice@remote.example', resolve: true)

      expect(remote_resolver).not_to have_received(:resolve_remote_account)
    end

    it 'does not ask for a bare name, a dotted word or a halfway handle' do
      service.call('john.doe', resolve: true)
      service.call('@john', resolve: true)
      service.call('john@', resolve: true)

      expect(remote_resolver).not_to have_received(:resolve_remote_account)
    end

    it 'does not ask without resolve' do
      service.call('carol@far.example')

      expect(remote_resolver).not_to have_received(:resolve_remote_account)
    end
  end

  describe 'indexes' do
    # 検索の間に actors を読んだ問い合わせそれぞれの、実行計画
    def plans_of_search(query)
      statements = []
      record = lambda do |*, payload|
        next if payload[:cached] || payload[:name] == 'SCHEMA'

        statements << [payload[:sql], payload[:binds]] if payload[:sql].match?(/\ASELECT\b.*\bFROM "actors"/m)
      end
      ActiveSupport::Notifications.subscribed(record, 'sql.active_record') { service.call(query) }

      statements.map do |sql, binds|
        ActiveRecord::Base.connection.select_all("EXPLAIN QUERY PLAN #{sql}", 'EXPLAIN', binds).pluck('detail').join("\n")
      end
    end

    it 'searches usernames and display names through the expression indexes' do
      plans = plans_of_search('ali')

      # 索引の順に全件を読む(SCAN)のではなく、索引で範囲を絞る(SEARCH)
      expect(plans).to include(a_string_including('SEARCH actors USING INDEX index_actors_on_lower_username'))
      expect(plans).to include(a_string_including('SEARCH actors USING INDEX index_actors_on_lower_display_name'))
    end
  end
end
