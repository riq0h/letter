# frozen_string_literal: true

require 'rails_helper'

# ストリーミングで配る出来事の直列化。投稿の外に出すアカウント(ブーストした人・通知の送り主・会話の相手)も
# 先読みし、前の出来事の先読みは使い回さない
RSpec.describe Streaming::Renderer do
  let(:user) { create(:actor) }
  let(:renderer) { described_class.new(user) }

  # 表示名に、そのサーバの絵文字を持つアカウント
  def remote_actor(name)
    create(:custom_emoji, :remote, shortcode: "#{name}_face", domain: "#{name}.example")
    create(:actor, :remote, domain: "#{name}.example", display_name: "#{name} :#{name}_face:")
  end

  # こちらの人の表示名にも絵文字があり、アカウント絵文字の先読みのキャッシュができる
  def give_user_an_emoji
    create(:custom_emoji, :remote, shortcode: 'shared_face', domain: 'elsewhere.example')
    user.update!(display_name: 'me :shared_face:')
  end

  def emoji_codes(account)
    account['emojis'].pluck('shortcode')
  end

  it 'includes the emojis of the account that boosted a post on the home timeline' do
    status = create(:activity_pub_object, :remote, actor: remote_actor('author'))
    reblog = create(:reblog, actor: remote_actor('booster'), object: status)
    HomeFeedEntry.create!(sort_id: reblog.timeline_id, object_id: status.id, reblog_id: reblog.id,
                          actor_id: reblog.actor_id, created_at: Time.current)

    payload = JSON.parse(renderer.home_item(reblog.timeline_id))

    expect(emoji_codes(payload['account'])).to eq(['booster_face'])
    expect(emoji_codes(payload['reblog']['account'])).to eq(['author_face'])
  end

  it "includes the emojis of the account that favourited the user's post" do
    give_user_an_emoji
    post = create(:activity_pub_object, actor: user)
    notification = create(:notification, account: user, from_account: remote_actor('fan'),
                                         notification_type: 'favourite', activity_id: post.id.to_s)

    payload = JSON.parse(renderer.notification(notification.id))

    expect(emoji_codes(payload['account'])).to eq(['fan_face'])
    expect(emoji_codes(payload['status']['account'])).to eq(['shared_face'])
  end

  describe 'the author of a link card' do
    def post_linking(url, **preview)
      LinkPreview.create!(url: url, title: 'Notes', **preview)
      create(:activity_pub_object, :remote, actor: remote_actor('poster'), content: %(<p><a href="#{url}">#{url}</a></p>))
    end

    it 'shows the account of the author with its emojis' do
      status = post_linking('https://blog.example/notes', author_actor: remote_actor('writer'))

      card = JSON.parse(renderer.status(status.id))['card']

      expect(emoji_codes(card['authors'].sole['account'])).to eq(['writer_face'])
    end

    it 'tells only the named user that the site is not listed for the account' do
      status = post_linking('https://blog.example/notes', unverified_author_actor: user)

      expect(JSON.parse(renderer.status(status.id))['card']).to include('authors' => [], 'missing_attribution' => true)
      expect(JSON.parse(described_class.new(create(:actor)).status(status.id))['card']).to include('missing_attribution' => false)
    end
  end

  it 'does not reuse what was preloaded for an earlier event' do
    renderer.status(create(:activity_pub_object, :remote, actor: remote_actor('author')).id)
    follower = remote_actor('follower')
    create(:activity_pub_object, :remote, actor: follower, published_at: Time.utc(2026, 11, 30, 12))
    notification = create(:notification, :follow_notification, account: user, from_account: follower)

    account = JSON.parse(renderer.notification(notification.id))['account']

    expect(emoji_codes(account)).to eq(['follower_face'])
    expect(account['last_status_at']).to eq('2026-11-30')
  end

  it 'includes the other participant of a conversation the user wrote last' do
    give_user_an_emoji
    friend = remote_actor('friend')
    create(:activity_pub_object, :remote, actor: friend, published_at: Time.utc(2026, 11, 30, 12))
    conversation = Conversation.create!(unread: false, last_status: create(:activity_pub_object, :direct, actor: user))
    [user, friend].each { |actor| conversation.conversation_participants.create!(actor: actor) }

    account = JSON.parse(renderer.conversation(conversation.id))['accounts'].first

    expect(account['id']).to eq(friend.id.to_s)
    expect(emoji_codes(account)).to eq(['friend_face'])
    expect(account['last_status_at']).to eq('2026-11-30')
  end
end
