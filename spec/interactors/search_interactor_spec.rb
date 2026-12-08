# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SearchInteractor do
  let(:current_user) { create(:actor) }
  let(:params) { { q: 'test query' } }

  describe '.search' do
    # 入力の途中の空の検索は失敗ではない(MastodonのSearchServiceと同じく空の結果)
    it 'returns empty results for an empty query' do
      result = described_class.search({ q: '' }, current_user)

      expect(result).to be_success
      expect(result.results).to eq(accounts: [], statuses: [], hashtags: [], collections: [])
    end

    it 'searches local accounts' do
      local_actor = create(:actor, username: 'testuser', local: true)
      search_params = { q: 'testuser' }

      result = described_class.search(search_params, current_user)

      expect(result).to be_success
      expect(result.results[:accounts]).to include(local_actor)
    end

    it 'searches hashtags' do
      tag = create(:tag, name: 'testtag', usage_count: 10)
      search_params = { q: '#testtag' }

      result = described_class.search(search_params, current_user)

      expect(result).to be_success
      expect(result.results[:hashtags]).to include(tag)
    end

    context 'when remote resolution is enabled' do
      let(:remote_resolver) { instance_double(Search::RemoteResolverService) }
      let(:search_params) { { q: 'user@example.com', resolve: 'true' } }

      before do
        allow(Search::RemoteResolverService).to receive(:new).and_return(remote_resolver)
        allow(remote_resolver).to receive(:resolve_remote_account).and_return(nil)
      end

      it 'attempts to resolve remote account' do
        result = described_class.search(search_params, current_user)

        expect(result).to be_success
        expect(remote_resolver).to have_received(:resolve_remote_account).with('user@example.com')
      end
    end

    context 'when search type is specified' do
      # 同じ検索語に、アカウント・投稿・ハッシュタグのどれもが当てはまる
      let!(:account) { create(:actor, username: 'gardening', local: true) }
      let!(:status) do
        create(:activity_pub_object, :note, actor: current_user, local: true, visibility: 'public',
                                            content: '<p>Notes about gardening in spring</p>')
      end
      let!(:tag) { create(:tag, name: 'gardening', usage_count: 3) }

      it 'returns all three kinds when no type is given' do
        result = described_class.search({ q: 'gardening' }, current_user)

        expect(result.results.transform_values(&:to_a)).to eq(accounts: [account], statuses: [status], hashtags: [tag], collections: [])
      end

      it 'searches only accounts for accounts type' do
        result = described_class.search({ q: 'gardening', type: 'accounts' }, current_user)

        expect(result).to be_success
        expect(result.results).to eq(accounts: [account], statuses: [], hashtags: [], collections: [])
      end

      it 'searches only statuses for statuses type' do
        result = described_class.search({ q: 'gardening', type: 'statuses' }, current_user)

        expect(result).to be_success
        expect(result.results[:statuses].to_a).to eq([status])
        expect(result.results).to include(accounts: [], hashtags: [])
      end

      it 'searches only hashtags for hashtags type' do
        result = described_class.search({ q: 'gardening', type: 'hashtags' }, current_user)

        expect(result).to be_success
        expect(result.results).to eq(accounts: [], statuses: [], hashtags: [tag], collections: [])
      end
    end
  end

  describe '#search' do
    subject(:interactor) { described_class.new(params, current_user) }

    context 'with @username format query' do
      let(:params) { { q: '@testuser' } }

      it 'processes as local username search' do
        local_actor = create(:actor, username: 'testuser', local: true)

        result = interactor.search

        expect(result).to be_success
        expect(result.results[:accounts]).to include(local_actor)
      end
    end

    context 'with URL format query' do
      let(:params) { { q: 'https://example.com/status/123', resolve: 'true' } }
      let(:remote_resolver) { instance_double(Search::RemoteResolverService) }

      before do
        allow(Search::RemoteResolverService).to receive(:new).and_return(remote_resolver)
        allow(remote_resolver).to receive(:resolve_remote_url).and_return(nil)
      end

      it 'attempts to resolve the URL' do
        result = interactor.search

        expect(result).to be_success
        expect(remote_resolver).to have_received(:resolve_remote_url).with('https://example.com/status/123')
      end
    end
  end
end
