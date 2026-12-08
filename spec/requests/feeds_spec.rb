# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Feeds', type: :request do
  let(:actor) { create(:actor, username: 'alice') }

  before do
    create(:activity_pub_object, actor: actor, object_type: 'Note', visibility: 'public',
                                 content: 'feed entry', published_at: 1.hour.ago)
  end

  describe 'GET /local.atom' do
    it 'returns the Atom feed to a feed reader' do
      get '/local.atom', headers: { 'Accept' => 'application/atom+xml' }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/atom+xml')
    end

    it 'returns the Atom feed to a browser asking for HTML' do
      get '/local.atom', headers: { 'Accept' => 'text/html,application/xhtml+xml' }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/atom+xml')
      expect(response.body).to include('feed entry')
    end
  end

  describe 'GET /@:username.rss' do
    it 'returns the RSS feed to a browser asking for HTML' do
      get '/@alice.rss', headers: { 'Accept' => 'text/html,application/xhtml+xml' }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/rss+xml')
      expect(response.body).to include('feed entry')
    end
  end

  describe 'GET /@:username/tagged/:tag.rss' do
    let(:garden) { create(:tag, name: 'garden', display_name: 'Garden') }

    def post_tagged(content, tags, visibility: 'public', actor: self.actor)
      create(:activity_pub_object, actor: actor, object_type: 'Note', visibility: visibility, content: content,
                                   published_at: 30.minutes.ago).tap do |post|
        tags.each { |tag| create(:object_tag, tag: tag, object: post) }
      end
    end

    def titles(body)
      Nokogiri::XML(body).xpath('//item/title').map(&:text)
    end

    it 'lists only the public posts of the account with the tag' do
      post_tagged('tulips in bloom', [garden])
      post_tagged('quiet tomatoes', [garden], visibility: 'unlisted')
      post_tagged('seeds for followers', [garden], visibility: 'private')
      post_tagged('a note to a friend', [garden], visibility: 'direct')
      post_tagged('rainy day', [create(:tag, name: 'weather')])
      post_tagged('roses elsewhere', [garden], actor: create(:actor, username: 'bob'))

      get '/@alice/tagged/Garden.rss'

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/rss+xml')
      expect(titles(response.body)).to contain_exactly('tulips in bloom', 'quiet tomatoes')
      expect(Nokogiri::XML(response.body).at_xpath('//channel/title').text).to start_with('alice #Garden')
    end

    it 'returns a feed without items for a tag the server does not know' do
      get '/@alice/tagged/unknown.rss'

      expect(response).to have_http_status(:ok)
      expect(titles(response.body)).to be_empty
    end
  end
end
