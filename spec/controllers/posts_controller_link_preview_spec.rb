# frozen_string_literal: true

require 'rails_helper'

# 投稿のページは、リンクプレビューをリンク先へ取りに行かずに表示する
RSpec.describe PostsController, type: :controller do
  include ActiveJob::TestHelper

  render_views

  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:url) { 'https://news.example/articles/tea' }
  let(:post_record) do
    create(:activity_pub_object, actor: owner, content: %(<p>読んだ <a href="#{url}">#{url}</a></p>))
  end

  before { allow(OgpFetcher).to receive(:fetch).and_return(nil) }

  it 'shows a stored preview, however old, without fetching the page' do
    LinkPreview.create!(url: url, title: 'お茶の記事', created_at: 1.month.ago, updated_at: 1.month.ago)

    get :show_html, params: { username: owner.username, id: post_record.id }

    expect(response.body).to include('お茶の記事')
    expect(OgpFetcher).not_to have_received(:fetch)
    expect(FetchLinkPreviewJob).to have_been_enqueued.with(url)
  end

  it 'shows the post without a card when no preview is stored, and fetches it in a job' do
    get :show_html, params: { username: owner.username, id: post_record.id }

    expect(response).to have_http_status(:ok)
    expect(OgpFetcher).not_to have_received(:fetch)
    expect(FetchLinkPreviewJob).to have_been_enqueued.with(url)
  end
end
