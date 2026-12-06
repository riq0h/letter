# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SearchQuery do
  include ActiveSupport::Testing::TimeHelpers

  subject(:query) { described_class.new(attributes) }

  let(:attributes) { {} }
  let(:actor) { create(:actor, local: true) }

  describe '#initialize' do
    it 'sets default limit and offset' do
      expect(query.limit).to eq(30)
      expect(query.offset).to eq(0)
    end

    context 'with custom parameters' do
      let(:test_time) { 1.hour.ago }
      let(:current_time) { Time.current }
      let(:query_with_params) do
        described_class.new(
          query: 'test',
          limit: 10,
          offset: 5,
          since_time: test_time,
          until_time: current_time
        )
      end

      it 'accepts all parameters correctly' do
        expect(query_with_params.query).to eq('test')
        expect(query_with_params.limit).to eq(10)
        expect(query_with_params.offset).to eq(5)
        expect(query_with_params.since_time).to eq(test_time)
        expect(query_with_params.until_time).to eq(current_time)
      end
    end
  end

  describe '#search' do
    context 'when query is blank' do
      let(:attributes) { { query: '' } }

      it 'returns empty array' do
        expect(query.search).to eq([])
      end
    end

    context 'when query is present' do
      let(:attributes) { { query: 'test content' } }

      let!(:matching) { create(:activity_pub_object, :note, actor: actor, content: 'test content') }

      before { create(:activity_pub_object, :note, actor: actor, content: 'something else') }

      it 'returns matching posts' do
        expect(query.search.to_a).to eq([matching])
      end
    end

    context 'with time range' do
      let(:attributes) { { query: 'test', since_time: 2.hours.ago, until_time: 1.hour.ago } }

      let!(:in_range) { travel_to(90.minutes.ago) { create(:activity_pub_object, :note, actor: actor, content: 'test content') } }

      before do
        travel_to(3.hours.ago) { create(:activity_pub_object, :note, actor: actor, content: 'test content, too early') }
        create(:activity_pub_object, :note, actor: actor, content: 'test content, too late')
      end

      it 'searches within time range' do
        expect(query.search.to_a).to eq([in_range])
      end
    end
  end

  describe '#timeline' do
    let!(:public_note) { create(:activity_pub_object, :note, actor: actor, visibility: 'public') }

    before do
      create(:activity_pub_object, :note, actor: actor, visibility: 'private')
      create(:activity_pub_object, :note, :remote, actor: create(:actor, :remote), visibility: 'public')
    end

    it 'returns local public notes only' do
      expect(query.timeline).to contain_exactly(public_note)
    end

    context 'with pagination' do
      let!(:older_note) { create(:activity_pub_object, :note, actor: actor, visibility: 'public') }
      let!(:newer_note) { create(:activity_pub_object, :note, actor: actor, visibility: 'public') }

      it 'supports max_id pagination' do
        result = query.timeline(max_id: newer_note.id)
        expect(result).to include(older_note)
        expect(result).not_to include(newer_note)
      end

      it 'supports min_id pagination' do
        result = query.timeline(min_id: older_note.id)
        expect(result).to include(newer_note)
        expect(result).not_to include(older_note)
      end
    end
  end

  describe '#user_posts' do
    let(:other_actor) { create(:actor) }
    let!(:public_note) { create(:activity_pub_object, :note, actor: actor, visibility: 'public') }
    let!(:unlisted_note) { create(:activity_pub_object, :note, actor: actor, visibility: 'unlisted') }

    before do
      create(:activity_pub_object, :note, actor: actor, visibility: 'private')
      create(:activity_pub_object, :note, actor: other_actor, visibility: 'public')
    end

    it 'returns public and unlisted posts for specific actor' do
      result = query.user_posts(actor.id)
      expect(result).to include(public_note, unlisted_note)
      expect(result.count).to eq(2)
    end

    context 'with max_id pagination' do
      it 'returns posts before max_id' do
        test_older_note = create(:activity_pub_object, :note, actor: actor, visibility: 'public')
        test_newer_note = create(:activity_pub_object, :note, actor: actor, visibility: 'public')

        result = query.user_posts(actor.id, max_id: test_newer_note.id)
        expect(result).to include(test_older_note)
        expect(result).not_to include(test_newer_note)
      end
    end
  end

  describe '#posts_in_time_range' do
    it 'returns posts within time range' do
      in_range = travel_to(90.minutes.ago) { create(:activity_pub_object, :note, actor: actor) }
      travel_to(3.hours.ago) { create(:activity_pub_object, :note, actor: actor) }
      create(:activity_pub_object, :note, actor: actor)

      expect(query.posts_in_time_range(2.hours.ago, 1.hour.ago)).to contain_exactly(in_range)
    end
  end

  describe '#user_posts_search' do
    let(:attributes) { { query: 'search term' } }

    context 'when query is blank' do
      let(:attributes) { { query: '' } }

      it 'returns empty array' do
        expect(query.user_posts_search(actor.id)).to eq([])
      end
    end

    context 'when query is present' do
      let!(:matching) { create(:activity_pub_object, :note, actor: actor, content: 'search term') }

      before do
        create(:activity_pub_object, :note, actor: actor, content: 'unrelated')
        create(:activity_pub_object, :note, actor: create(:actor, local: true), content: 'search term of another account')
      end

      it 'searches for matching posts by actor' do
        result = query.user_posts_search(actor.id)
        expect(result.to_a).to eq([matching])
      end
    end
  end

  describe '#fts_match_expression (trigram)' do
    it 'wraps a single word as a quoted substring without a prefix operator' do
      expect(query.send(:fts_match_expression, ['クラッチ'])).to eq('"クラッチ"')
    end

    it 'joins multiple words with AND as quoted substrings' do
      expect(query.send(:fts_match_expression, %w[クラッチ バッグ])).to eq('"クラッチ" AND "バッグ"')
    end

    it 'doubles a quotation mark inside a word' do
      expect(query.send(:fts_match_expression, ['a"b"c'])).to eq('"a""b""c"')
    end
  end
end
