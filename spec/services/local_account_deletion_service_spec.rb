# frozen_string_literal: true

require 'rails_helper'

# 管理ツールのアカウント削除。投稿や関係を、それを指す行ごと消し、フォロワーなどのサーバに
# アカウントの削除(Delete)を1回だけ送る(MastodonのDeleteAccountServiceと同じ)
RSpec.describe LocalAccountDeletionService do
  include ActiveJob::TestHelper

  let(:account) { create(:actor, username: 'alice') }
  let(:other_account) { create(:actor, username: 'bob') }
  let(:follower) do
    create(:actor, :remote, domain: 'followers.example', inbox_url: 'https://followers.example/users/mio/inbox',
                            shared_inbox_url: 'https://followers.example/inbox')
  end
  let(:followed) { create(:actor, :remote, domain: 'followed.example', inbox_url: 'https://followed.example/users/ren/inbox') }
  let(:requester) { create(:actor, :remote, domain: 'requests.example', inbox_url: 'https://requests.example/users/sora/inbox') }
  let(:stranger) { create(:actor, :remote, domain: 'stranger.example', inbox_url: 'https://stranger.example/users/kai/inbox') }
  let!(:relay) { create(:relay, :accepted) }
  let(:sender) { instance_double(ActivitySender) }

  before do
    stub_const("#{described_class}::PAUSE_BETWEEN_BATCHES", 0)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })
  end

  # 投稿(タグ・メンション・添付・投票・編集・ピン留め付き)と、それへのほかの人の反応
  def create_posts(account)
    post = create(:activity_pub_object, actor: account)
    ObjectTag.create!(object: post, tag: create(:tag, name: 'ruby'))
    Mention.create!(object: post, actor: follower)
    create(:media_attachment, actor: account, object: post)
    create(:status_edit, object: post)
    create(:pinned_status, actor: account, object: post)
    poll = create(:poll, object: create(:activity_pub_object, actor: account, object_type: 'Question', content: nil))
    PollVote.create!(poll: poll, actor: other_account, choice: 0)

    other_post = create(:activity_pub_object, actor: other_account)
    create(:quote_post, object: other_post, quoted_object: post, actor: other_account)
    create(:favourite, actor: follower, object: post)
    create(:reblog, actor: other_account, object: post)
    Bookmark.create!(actor: other_account, object: post)
    filter = Filter.create!(actor: other_account, title: 'hide', context: ['home'], filter_action: 'hide')
    FilterStatus.create!(filter: filter, status: post)
    [post, other_post]
  end

  # アカウントがほかの人の投稿にしたこと(お気に入り・ブースト・ブックマーク)と、まだ載せていない添付
  def create_reactions(account, other_post)
    create(:favourite, actor: account, object: other_post)
    create(:reblog, actor: account, object: other_post)
    Bookmark.create!(actor: account, object: other_post)
    Mention.create!(object: other_post, actor: account)
    create(:media_attachment, actor: account)
  end

  # フォロー・ブロック・ミュート・メモなど、ほかのアカウントとの関係
  def create_relationships(account)
    create(:follow, :accepted, actor: follower, target_actor: account)
    create(:follow, :accepted, actor: account, target_actor: followed)
    create(:follow, actor: requester, target_actor: account)
    create(:block, actor: account, target_actor: stranger)
    create(:mute, actor: account, target_actor: stranger)
    create(:domain_block, actor: account, domain: 'spam.example')
    AccountNote.create!(actor: other_account, target_actor: account, comment: 'met at a meetup')
    create(:list_membership, list: create(:list, actor: account), actor: followed)
    create(:list_membership, list: create(:list, actor: other_account), actor: account)
  end

  # フィルタ・既読の位置・タグ・予約投稿・通知・プッシュ通知の購読・会話・既読にしたお知らせなどの設定
  def create_settings(account)
    AnnouncementDismissal.create!(actor: account, announcement: Announcement.create!(content: '<p>notice</p>', published: true))
    Filter.create!(actor: account, title: 'spoilers', context: ['home'], filter_action: 'warn')
          .filter_keywords.create!(keyword: 'spoiler', whole_word: true)
    Marker.create!(actor: account, timeline: 'home', last_read_id: '1')
    FeaturedTag.create!(actor: account, tag: create(:tag, name: 'books'))
    FollowedTag.create!(actor: account, tag: create(:tag, name: 'cats'))
    create(:scheduled_status, actor: account)
    create(:notification, account: account, from_account: follower)
    create(:notification, account: other_account, from_account: account)
    create(:web_push_subscription, actor: account)
    conversation = create(:conversation)
    create(:conversation_participant, conversation: conversation, actor: account)
    create(:conversation_participant, conversation: conversation, actor: other_account)
  end

  def populate(account)
    posts = create_posts(account)
    create_reactions(account, posts.last)
    create_relationships(account)
    create_settings(account)
    posts
  end

  it 'deletes the account with its posts and every row that refers to them' do
    post, other_post = populate(account)

    result = described_class.new(account).call

    expect(result.username).to eq('alice')
    expect(Actor.exists?(account.id)).to be false
    expect(ActivityPubObject.where(actor_id: account.id)).to be_empty
    expect(ObjectTag.where(object_id: post.id)).to be_empty
    expect(Mention.where(object_id: post.id).or(Mention.where(actor_id: account.id))).to be_empty
    expect(MediaAttachment.where(actor_id: account.id)).to be_empty
    expect([Poll, PollVote, StatusEdit, PinnedStatus, QuotePost, FilterStatus].sum(&:count)).to eq(0)
    [Favourite, Reblog, Bookmark].each do |model|
      expect(model.where(object_id: post.id).or(model.where(actor_id: account.id))).to be_empty, model.name
    end
    expect(ActivityPubObject.exists?(other_post.id)).to be true
    expect(Tag.where(name: %w[ruby books cats]).count).to eq(3)
  end

  it 'deletes its relationships, settings and access to this server' do
    populate(account)

    described_class.new(account).call

    expect(Follow.where(actor_id: account.id).or(Follow.where(target_actor_id: account.id))).to be_empty
    expect(Notification.where(account_id: account.id).or(Notification.where(from_account_id: account.id))).to be_empty
    expect(AccountNote.where(target_actor_id: account.id)).to be_empty
    expect(Doorkeeper::AccessToken.where(resource_owner_id: account.id)).to be_empty
    [Block, Mute, DomainBlock, List, ListMembership, Filter, Marker, FeaturedTag, FollowedTag, ScheduledStatus,
     WebPushSubscription, ConversationParticipant, AnnouncementDismissal].each do |model|
      expect(model.where(actor_id: account.id)).to be_empty, model.name
    end
    expect(Actor.where(id: [other_account.id, follower.id, followed.id, requester.id, stranger.id]).count).to eq(5)
  end

  it 'sends the deletion of the account once to the followers, the followed accounts and the relays' do
    populate(account)
    deletion = hash_including('type' => 'Delete', 'actor' => account.ap_id, 'object' => account.ap_id,
                              'to' => ['https://www.w3.org/ns/activitystreams#Public'])

    described_class.new(account).call

    ['https://followers.example/inbox', followed.inbox_url, requester.inbox_url, relay.inbox_url].each do |inbox|
      expect(sender).to have_received(:send_activity).with(hash_including(activity: deletion, target_inbox: inbox)).once
    end
    expect(sender).to have_received(:send_activity).exactly(4).times
  end

  it 'sends neither the deletion of each post nor the undoing of each block' do
    populate(account)
    queued_before = enqueued_jobs.size

    described_class.new(account).call

    expect(enqueued_jobs.drop(queued_before).pluck(:job)).not_to include(SendActivityJob, SendUnblockJob, SendPinnedStatusRemoveJob)
    expect(Activity.where(activity_type: 'Delete')).to be_empty
  end

  it 'removes its posts from the home feed shared with the other account' do
    other_entry = HomeFeedEntry.create!(sort_id: '2', object_id: '2', actor_id: followed.id, created_at: Time.current)
    HomeFeedEntry.create!(sort_id: '1', object_id: '1', actor_id: account.id, created_at: Time.current)
    other_account

    described_class.new(account).call

    expect(HomeFeedEntry.pluck(:id)).to eq([other_entry.id])
  end

  it 'clears the home feed when no account of this server remains' do
    HomeFeedEntry.create!(sort_id: '2', object_id: '2', actor_id: followed.id, created_at: Time.current)

    described_class.new(account).call

    expect(HomeFeedEntry.count).to eq(0)
  end

  # 途中で止まっても、消し終えたものは依存する行ごと消えている。もう一度実行すれば残りを消せる
  it 'finishes the deletion when run again after it stopped halfway' do
    post, = populate(account)
    stopped = described_class.new(account)
    allow(stopped).to receive(:deliver_deletion).and_raise(IOError, 'connection reset')

    expect { stopped.call }.to raise_error(IOError)
    expect(ActivityPubObject.exists?(post.id)).to be false
    expect(ObjectTag.where(object_id: post.id)).to be_empty
    expect(Actor.exists?(account.id)).to be true

    described_class.new(account.reload).call

    expect(Actor.exists?(account.id)).to be false
  end

  it 'refuses an account of another server' do
    expect { described_class.new(stranger) }.to raise_error(ArgumentError)
  end

  describe '.find_account' do
    it 'finds an account of this server by its username, or by its ID when only digits are given' do
      account

      expect(described_class.find_account('alice')).to eq(account)
      expect(described_class.find_account(" #{account.id} ")).to eq(account)
      expect(described_class.find_account('')).to be_nil
    end

    it 'does not find an account of another server, even by its ID' do
      expect(described_class.find_account(stranger.id.to_s)).to be_nil
      expect(described_class.find_account(stranger.username)).to be_nil
    end

    it 'reads digits as a username first' do
      digits = create(:actor, username: account.id.to_s)

      expect(described_class.find_account(account.id.to_s)).to eq(digits)
    end
  end
end
