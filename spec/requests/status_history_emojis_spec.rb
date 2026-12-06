# frozen_string_literal: true

require 'rails_helper'

# 編集履歴(GET /api/v1/statuses/:id/history)の各版の emojis には、その版の本文とCWに書かれたカスタム絵文字を入れる
# (MastodonのStatusEdit#emojis と同じ)。同じ名前の絵文字が複数のサーバにあれば、投稿者のサーバのものを使う
RSpec.describe 'Custom emojis in the edit history of a status', type: :request do
  let(:author) do
    create(:actor, :remote, username: 'bob', domain: 'far.example', ap_id: 'https://far.example/users/bob',
                            inbox_url: 'https://far.example/users/bob/inbox')
  end

  before do
    create(:custom_emoji, :remote, shortcode: 'wave', domain: 'other.example', image_url: 'https://other.example/emoji/wave.png')
    create(:custom_emoji, :remote, shortcode: 'wave', domain: 'far.example', image_url: 'https://far.example/emoji/wave.png')
    create(:custom_emoji, :remote, shortcode: 'sun', domain: 'far.example', image_url: 'https://far.example/emoji/sun.png')
  end

  def emoji_urls(version)
    version['emojis'].to_h { |emoji| [emoji['shortcode'], emoji['url']] }
  end

  it 'lists the emojis of each version, taking those of the author server first' do
    status = create(:activity_pub_object, :remote, actor: author, content: '<p>Hello :wave:</p>', summary: ':sun: spoilers')
    StatusEdit.create_snapshot(status, at: 1.hour.ago)
    status.update!(content: '<p>Hello again :wave:</p>', summary: nil, edited_at: Time.current)

    get "/api/v1/statuses/#{status.id}/history"

    expect(response).to have_http_status(:ok)
    versions = response.parsed_body
    expect(versions.size).to eq(2)
    expect(emoji_urls(versions.first)).to eq(
      'wave' => 'https://far.example/emoji/wave.png', 'sun' => 'https://far.example/emoji/sun.png'
    )
    expect(emoji_urls(versions.last)).to eq('wave' => 'https://far.example/emoji/wave.png')
  end
end
