# frozen_string_literal: true

require 'rails_helper'

# リンクのプレビューにするURLの選び方(Mastodonの FetchLinkCardService#skip_link? と同じ考え方)
RSpec.describe TextLinkingHelper, type: :helper do
  def preview_urls(content)
    helper.extract_urls_from_content(content)
  end

  it 'skips the link of the quote fallback paragraph' do
    content = '<p class="quote-inline">RE: <a href="https://misskey.example/notes/9abc">https://misskey.example/notes/9abc</a></p>' \
              '<p>Read <a href="https://news.example/articles/tea">this</a></p>'

    expect(preview_urls(content)).to eq(['https://news.example/articles/tea'])
  end

  it 'skips mention and hashtag links by their class and rel' do
    content = '<p><span class="h-card"><a href="https://lemmy.example/u/kumo" class="u-url mention">@kumo</a></span> ' \
              '<a href="https://gts.example/@sora" class="mention">@sora</a> ' \
              '<a href="https://social.example/tags/tea" rel="tag nofollow">#tea</a> ' \
              '<a href="https://news.example/articles/tea">article</a></p>'

    expect(preview_urls(content)).to eq(['https://news.example/articles/tea'])
  end

  it 'skips links with a scheme other than http(s)' do
    content = '<p><a href="gemini://capsule.example/log.gmi">capsule</a> ' \
              '<a href="magnet:?xt=urn:btih:c12fe1c06bba254a9dc9f519b335aa7c1367a88a&amp;tr=https://tracker.example/announce">notes</a> ' \
              '<a href="https://news.example/articles/tea">article</a></p>'

    expect(preview_urls(content)).to eq(['https://news.example/articles/tea'])
  end

  it 'keeps articles under an @author path and posts of other servers' do
    content = '<p><a href="https://blog.example/@author/a-story-about-tea">story</a> ' \
              '<a href="https://social.example/@kumo/1234">post</a></p>'

    expect(preview_urls(content)).to eq(['https://blog.example/@author/a-story-about-tea', 'https://social.example/@kumo/1234'])
  end

  it 'still skips bare links to an account page' do
    content = '<p><a href="https://social.example/@kumo">kumo</a> <a href="https://social.example/users/kumo/">kumo</a></p>'

    expect(preview_urls(content)).to be_empty
  end

  it 'matches the excluded sites by the whole domain' do
    content = '<p><a href="https://bsky.app/profile/kumo">a</a> <a href="https://go.bsky.app/x">b</a> ' \
              '<a href="https://notbsky.app.example/news">c</a></p>'

    expect(preview_urls(content)).to eq(['https://notbsky.app.example/news'])
  end
end
