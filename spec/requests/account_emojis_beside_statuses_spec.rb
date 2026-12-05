# frozen_string_literal: true

require 'rails_helper'

# 投稿と一緒に出すアカウント(ブーストした人・通知の送り主)の絵文字も、そのアカウントのサーバの版で出す
RSpec.describe 'Account emojis beside statuses', type: :request do
  let(:user) { create(:actor) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read', expires_in: 2.hours)
  end
  let(:auth) { { 'Authorization' => "Bearer #{access_token.token}" } }

  # 表示名に、そのサーバの絵文字(shortcode)を持つアカウント。絵文字を返す
  def remote_actor(name, shortcode: "#{name}_face")
    emoji = create(:custom_emoji, :remote, shortcode: shortcode, domain: "#{name}.example",
                                           image_url: "https://#{name}.example/emoji/#{shortcode}.png")
    [create(:actor, :remote, domain: "#{name}.example", display_name: "#{name} :#{shortcode}:"), emoji]
  end

  def emoji_urls(account)
    account['emojis'].pluck('url')
  end

  it 'keeps the emoji of each server when the author and the booster use the same shortcode on the home timeline' do
    author, author_emoji = remote_actor('author', shortcode: 'blobcat')
    booster, booster_emoji = remote_actor('booster', shortcode: 'blobcat')
    create(:follow, actor: user, target_actor: booster, accepted: true)
    Reblog.create!(actor: booster, object: create(:activity_pub_object, :remote, actor: author))

    get '/api/v1/timelines/home', headers: auth

    boost = response.parsed_body.first
    expect(emoji_urls(boost['account'])).to eq([booster_emoji.url])
    expect(emoji_urls(boost['reblog']['account'])).to eq([author_emoji.url])
  end

  it 'includes the emojis of the account that sent a notification' do
    create(:custom_emoji, :remote, shortcode: 'shared_face', domain: 'elsewhere.example')
    user.update!(display_name: 'me :shared_face:')
    fan, fan_emoji = remote_actor('fan')
    notification = create(:notification, account: user, from_account: fan, notification_type: 'favourite',
                                         activity_id: create(:activity_pub_object, actor: user).id.to_s)

    get "/api/v1/notifications/#{notification.id}", headers: auth

    expect(emoji_urls(response.parsed_body['account'])).to eq([fan_emoji.url])
  end

  it 'includes the emojis of the account whose boosts fill a page of its statuses' do
    author, = remote_actor('author')
    booster, booster_emoji = remote_actor('booster')
    boost = Reblog.create!(actor: booster, object: create(:activity_pub_object, :remote, actor: author))

    get "/api/v1/accounts/#{booster.id}/statuses", headers: auth

    expect(response.parsed_body.pluck('id')).to eq([boost.timeline_id])
    expect(emoji_urls(response.parsed_body.first['account'])).to eq([booster_emoji.url])
  end
end
