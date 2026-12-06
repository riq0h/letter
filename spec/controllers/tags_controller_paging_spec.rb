# frozen_string_literal: true

require 'rails_helper'

# 公開のタグページ(/tags/:name)は、1ページぶんの投稿だけをSQLで読む
RSpec.describe TagsController, type: :controller do
  render_views

  let(:actor) { create(:actor, local: true) }
  let(:tag) { create(:tag, name: 'tea') }

  def tagged_post(**attributes)
    post = create(:activity_pub_object, :note, actor: actor, local: true, visibility: 'public', **attributes)
    ObjectTag.create!(object: post, tag: tag)
    post
  end

  # リクエストの間に読み込んだ投稿の件数
  def loaded_posts(&)
    count = 0
    counter = lambda do |_name, _start, _finish, _id, payload|
      count += payload[:record_count] if payload[:class_name] == 'ActivityPubObject'
    end
    ActiveSupport::Notifications.subscribed(counter, 'instantiation.active_record', &)
    count
  end

  context 'when the tag has more posts than one page' do
    let!(:posts) { Array.new(35) { |i| tagged_post(content: "お茶の話 #{i}") } }
    let(:ordered) { posts.sort_by(&:id).reverse }

    it 'renders the newest 30 posts and a frame for the rest' do
      get :show, params: { name: 'tea' }

      expect(response).to have_http_status(:ok)
      expect(response.body.scan('<article').size).to eq(30)
      expect(response.body).to include(%(id="load_more_post_#{ordered[29].id}"))
    end

    it 'loads only the posts of the page' do
      count = loaded_posts { get :show, params: { name: 'tea' } }

      expect(count).to be <= 30
    end

    it 'continues from max_id without waiting, and stops when nothing is left' do
      allow(controller).to receive(:sleep)

      count = loaded_posts { get :show, params: { name: 'tea', max_id: "post_#{ordered[29].id}" } }

      expect(controller).not_to have_received(:sleep)
      expect(response.body.scan('<article').size).to eq(5)
      expect(response.body).not_to include('max_id=')
      expect(count).to be <= 5
    end
  end

  it 'orders by post id and leaves out posts that are not public' do
    older = tagged_post(content: '先に書いた投稿')
    newer = tagged_post(content: '後に書いた投稿')
    tagged_post(content: 'フォロワー限定の投稿', visibility: 'private')
    # 公開日時がIDの順と食い違っていても、IDの新しい順に並べる
    older.update_columns(published_at: 1.minute.from_now)

    get :show, params: { name: 'tea' }

    expect(response.body).not_to include('フォロワー限定の投稿')
    expect(response.body.index('後に書いた投稿')).to be < response.body.index('先に書いた投稿')
    expect(newer.id).to be > older.id
  end

  it 'shows the empty message for a tag without public posts' do
    tag

    get :show, params: { name: 'tea' }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('このタグの投稿はまだありません')
  end

  it 'returns 404 for an unknown tag' do
    get :show, params: { name: 'nothing' }

    expect(response).to have_http_status(:not_found)
  end
end
