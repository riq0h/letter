# frozen_string_literal: true

require 'rails_helper'

# フィルタのキーワードは keywords_attributes で、idで指したものを変え、_destroyが真のものを消し、
# idの無いものを足す。フィルタと一緒に1つのトランザクションで保存する(MastodonのApi::V2::FiltersControllerと同じ)
RSpec.describe 'Keywords of a filter', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:json_headers) { headers.merge('Content-Type' => 'application/json') }
  let(:filter) { Filter.create!(actor: owner, title: 'Spoilers', context: %w[home], filter_action: 'warn') }
  let!(:kept) { filter.filter_keywords.create!(keyword: 'finale', whole_word: false) }
  let!(:removed) { filter.filter_keywords.create!(keyword: 'ending', whole_word: true) }
  let!(:untouched) { filter.filter_keywords.create!(keyword: 'plot', whole_word: true) }

  def update_filter(body)
    put "/api/v2/filters/#{filter.id}", params: body.to_json, headers: json_headers
  end

  def keywords
    filter.filter_keywords.reload.order(:id).map { |keyword| [keyword.keyword, keyword.whole_word] }
  end

  describe 'PUT /api/v2/filters/:id' do
    it 'changes, removes and adds keywords in place, and leaves the others alone' do
      update_filter(keywords_attributes: [{ id: kept.id.to_s, keyword: 'finale', whole_word: true },
                                          { id: removed.id.to_s, _destroy: true },
                                          { keyword: 'twist' }])

      expect(response).to have_http_status(:ok)
      expect(keywords).to eq([['finale', true], ['plot', true], ['twist', true]])
      expect(filter.filter_keywords.find_by(keyword: 'finale').id).to eq(kept.id)
      expect(response.parsed_body['keywords'].pluck('keyword')).to contain_exactly('finale', 'plot', 'twist')
    end

    it 'reads whole_word as a JSON boolean, and keeps it when it is not sent' do
      update_filter(keywords_attributes: [{ id: removed.id.to_s, whole_word: false }, { id: untouched.id.to_s, keyword: 'plots' }])

      expect(response).to have_http_status(:ok)
      expect(keywords).to eq([['finale', false], ['ending', false], ['plots', true]])
    end

    it 'accepts the keywords as a hash keyed by index (keywords_attributes[0][keyword]=...)' do
      put "/api/v2/filters/#{filter.id}",
          params: { keywords_attributes: { '0' => { id: removed.id, _destroy: '1' }, '1' => { keyword: 'cliffhanger', whole_word: 'false' } } },
          headers: headers

      expect(response).to have_http_status(:ok)
      expect(keywords).to eq([['finale', false], ['plot', true], ['cliffhanger', false]])
    end

    it 'can remove a keyword and add it again in one update' do
      update_filter(keywords_attributes: [{ id: removed.id.to_s, _destroy: true }, { keyword: 'ending', whole_word: false }])

      expect(response).to have_http_status(:ok)
      expect(keywords).to eq([['finale', false], ['plot', true], ['ending', false]])
    end

    it 'changes nothing and answers 422 when a keyword cannot be saved' do
      update_filter(title: 'Renamed', keywords_attributes: [{ id: removed.id.to_s, _destroy: true }, { keyword: '', whole_word: true }])

      expect(response).to have_http_status(:unprocessable_content)
      expect(filter.reload.title).to eq('Spoilers')
      expect(keywords).to eq([['finale', false], ['ending', true], ['plot', true]])
    end

    it 'answers 422 when the same keyword would be there twice' do
      update_filter(keywords_attributes: [{ keyword: 'plot' }])

      expect(response).to have_http_status(:unprocessable_content)
      expect(keywords).to eq([['finale', false], ['ending', true], ['plot', true]])
    end

    it 'answers 404 for a keyword of another filter and changes nothing' do
      other = Filter.create!(actor: owner, title: 'Other', context: %w[home], filter_action: 'warn')
      foreign = other.filter_keywords.create!(keyword: 'elsewhere')

      update_filter(title: 'Renamed', keywords_attributes: [{ id: foreign.id.to_s, _destroy: true }])

      expect(response).to have_http_status(:not_found)
      expect(FilterKeyword.exists?(foreign.id)).to be(true)
      expect(filter.reload.title).to eq('Spoilers')
    end

    it 'keeps the keywords when keywords_attributes is not sent, and saves the context' do
      update_filter(title: 'Renamed', context: %w[home public])

      expect(response).to have_http_status(:ok)
      expect(filter.reload).to have_attributes(title: 'Renamed', context: %w[home public])
      expect(keywords.size).to eq(3)
    end
  end

  describe 'POST /api/v2/filters' do
    it 'creates the filter with its keywords, matching whole words unless told otherwise' do
      post '/api/v2/filters', params: { title: 'Sports', context: %w[home public],
                                        keywords_attributes: [{ keyword: 'match' }, { keyword: 'goal', whole_word: false }] }.to_json,
                              headers: json_headers

      expect(response).to have_http_status(:ok)
      created = owner.filters.find(response.parsed_body['id'])
      expect(created.filter_keywords.order(:id).map { |keyword| [keyword.keyword, keyword.whole_word] })
        .to eq([['match', true], ['goal', false]])
    end

    it 'leaves no filter behind when a keyword cannot be saved' do
      expect do
        post '/api/v2/filters', params: { title: 'Sports', context: %w[home],
                                          keywords_attributes: [{ keyword: 'match' }, { keyword: '', whole_word: true }] }.to_json,
                                headers: json_headers
      end.not_to change(Filter, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(FilterKeyword.where(keyword: 'match')).to be_empty
    end
  end
end
