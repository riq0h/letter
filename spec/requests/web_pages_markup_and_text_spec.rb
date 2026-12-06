# frozen_string_literal: true

require 'rails_helper'

# 公開ページのHTMLの組み立てと、本文から作る説明文・フィードの題名
RSpec.describe 'Public pages', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }

  def post_with(content, **attributes)
    create(:activity_pub_object, :note, actor: owner, local: true, visibility: 'public', content: content, **attributes)
  end

  describe 'page structure' do
    it 'has a single main element with the footer outside of it on the home page' do
      post_with('<p>hello</p>')

      get '/'

      expect(response.body.scan('<main').size).to eq(1)
      expect(response.body.index('</main>')).to be < response.body.index('<footer')
      expect(response.body.scan(/<div\b/).size).to eq(response.body.scan('</div>').size)
    end

    it 'has a single main element on a tag page' do
      create(:tag, name: 'letters')

      get '/tags/letters'

      expect(response).to have_http_status(:ok)
      expect(response.body.scan('<main').size).to eq(1)
    end

    it 'lets a search from the header change the address, so that a reload keeps the results' do
      get '/'

      form = response.body[/<form[^>]*search[^>]*>/]
      expect(form).to include('data-turbo-frame="search_results"', 'data-turbo-action="advance"')
    end

    it 'keeps the search box on a reloaded result page, searching within the same profile' do
      get '/search/index', params: { q: 'hello', username: owner.username }

      expect(response.body).to match(/<form[^>]*search[^>]*>/)
      expect(response.body).to match(/<input[^>]*name="username"[^>]*value="owner"|<input[^>]*value="owner"[^>]*name="username"/)
    end

    it 'goes back to the list when the search is empty' do
      get '/search/index', params: { q: '' }
      expect(response).to redirect_to('/')

      get '/search/index', params: { q: ' ', username: owner.username }
      expect(response).to redirect_to("/@#{owner.username}")
    end
  end

  describe 'text taken from a post' do
    let(:status) { post_with('<p>Tom &amp; Jerry &lt;3 cheese</p><p>Second line</p>') }

    it 'escapes the description of the post page once' do
      get "/@#{owner.username}/#{status.id}"

      expect(response.body).to include('<meta property="og:description" content="Tom &amp; Jerry &lt;3 cheese Second line">')
    end

    it 'escapes the entry title of the Atom feed once' do
      status

      get '/local.atom'

      expect(response.body).to include('<title>Tom &amp; Jerry &lt;3 cheese Second line</title>')
    end

    it 'escapes the item title and the channel description of the RSS feed once' do
      status
      owner.update!(note: '<p>Cats &amp; dogs</p>')

      get "/@#{owner.username}.rss"

      expect(response.body).to include('<title>Tom &amp; Jerry &lt;3 cheese Second line</title>')
      expect(response.body).to include('<description>Cats &amp; dogs</description>')
    end
  end

  describe 'feeds' do
    it 'gives the Atom feed a fixed id and an update time even without posts' do
      get '/local.atom', params: { utm_source: 'reader' }

      expect(response.body).to include('<id>http://www.example.com/local.atom</id>')
      expect(response.body).to match(/<updated>\d{4}-\d{2}-\d{2}T/)
    end

    it 'leaves replies to other people out of the RSS feed and keeps replies to own posts' do
      first = post_with('<p>thread start</p>')
      post_with('<p>thread continues</p>', in_reply_to_ap_id: first.ap_id)
      post_with('<p>answer to someone</p>', in_reply_to_ap_id: 'https://remote.example/notes/1')
      post_with('<p>private thread part</p>', in_reply_to_ap_id: first.ap_id, visibility: 'private')

      get "/@#{owner.username}.rss"

      expect(response.body).to include('thread start', 'thread continues')
      expect(response.body).not_to include('answer to someone')
      expect(response.body).not_to include('private thread part')
    end
  end
end
