# frozen_string_literal: true

require 'rails_helper'

# テストの土台(spec/support)の約束ごと
RSpec.describe 'Test environment' do # rubocop:disable RSpec/DescribeClass
  describe 'outbound network' do
    it 'answers that a name outside this host cannot be resolved, without asking a name server' do
      expect(Resolv.getaddresses('remote.example')).to eq([])
      expect(Resolv.getaddresses('localhost')).not_to be_empty
    end

    it 'makes a fetch that no spec replaced end as an unreachable server' do
      expect(ActivityPubHttpClient.fetch_object('https://remote.example/users/kai')).to be_nil
      expect { OutboundHttp.get('https://remote.example/') }.to raise_error(OutboundHttp::BlockedAddressError)
    end

    it 'refuses to open a connection to another host, even where the application rescues errors' do
      allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])

      expect { OutboundHttp.get('https://remote.example/') }.to raise_error(OutboundNetworkGuard::BlockedConnection)
      expect do
        ActivitySender.new.send_activity(activity: { 'type' => 'Create' }, target_inbox: 'https://remote.example/inbox',
                                         signing_actor: create(:actor))
      end.to raise_error(OutboundNetworkGuard::BlockedConnection)
    end
  end

  describe 'cache' do
    it 'remembers nothing by default' do
      Rails.cache.write('test_environment:probe', true)

      expect(Rails.cache.read('test_environment:probe')).to be_nil
    end

    it 'remembers within an example tagged :memory_cache', :memory_cache do
      expect(Rails.cache.write('test_environment:probe', true, unless_exist: true)).to be(true)
      expect(Rails.cache.write('test_environment:probe', true, unless_exist: true)).to be(false)
    end
  end

  describe 'server name' do
    it 'is the same in the URLs built from the base URL and in those built by the route helpers' do
      base_url = Rails.application.config.activitypub.base_url

      expect(Rails.application.routes.url_helpers.media_proxy_url('1')).to start_with("#{base_url}/")
      expect(create(:actor).ap_id).to start_with("#{base_url}/")
    end
  end
end
