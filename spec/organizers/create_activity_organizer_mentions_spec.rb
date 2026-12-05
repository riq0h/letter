# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投稿のメンションは、メンションされた人を全員記録する(Mastodonと同じ)。知らないアカウントは
# 少し後にジョブで取りに行く。通知は、こちらのユーザ宛てだけに作る
RSpec.describe CreateActivityOrganizer do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:bob) { create(:actor, :remote, username: 'bob', domain: 'other.example', ap_id: 'https://other.example/users/bob') }
  let(:dave) { create(:actor, :remote, username: 'dave', domain: 'other.example', ap_id: 'https://other.example/users/dave') }
  let(:unknown_uri) { 'https://far.example/users/carol' }
  let(:note_id) { 'https://remote.example/notes/1' }

  before { create(:follow, :accepted, actor: owner, target_actor: sender) }

  def mention(href)
    { 'type' => 'Mention', 'href' => href }
  end

  def create_activity(tags, content: '<p>Hello everyone</p>')
    { 'type' => 'Create', 'actor' => sender.ap_id,
      'object' => { 'id' => note_id, 'type' => 'Note', 'attributedTo' => sender.ap_id, 'content' => content,
                    'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => Time.current.iso8601,
                    'tag' => tags } }
  end

  def resolve_jobs
    enqueued_jobs.select { |job| job['job_class'] == 'ResolveMentionJob' }
  end

  it 'records the known accounts at once and resolves the unknown one a little later' do
    freeze_time do
      object = described_class.call(create_activity([mention(bob.ap_id), mention(owner.ap_id), mention(unknown_uri)]),
                                    sender).object

      expect(object.mentioned_actors).to contain_exactly(bob, owner)
      expect(resolve_jobs.pluck('arguments')).to eq([[object.id, unknown_uri]])
      expect(Time.zone.at(resolve_jobs.first[:at])).to be_between(30.seconds.from_now, 600.seconds.from_now)
    end
  end

  it 'notifies only the account on this server' do
    object = described_class.call(create_activity([mention(bob.ap_id), mention(owner.ap_id)]), sender).object

    expect(object.mentions.count).to eq(2)
    expect(Notification.where(notification_type: 'mention').pluck(:account_id)).to eq([owner.id])
  end

  it 'records each account once despite a repeated tag and a mention found in the text first' do
    tags = [mention(bob.ap_id), mention(bob.ap_id), mention(owner.ap_id), mention(dave.ap_id)]

    object = described_class.call(create_activity(tags, content: '<p>@bob@other.example hello</p>'), sender).object

    expect(object.mentions.group(:actor_id).count.values).to all(eq(1))
    expect(object.mentioned_actors).to contain_exactly(bob, owner, dave)
  end

  it 'keeps recording the others when one mention was just recorded by another process' do
    allow(Mention).to receive(:find_or_create_by).and_call_original
    allow(Mention).to receive(:find_or_create_by).with(hash_including(actor: bob)).and_raise(ActiveRecord::RecordNotUnique)

    object = described_class.call(create_activity([mention(bob.ap_id), mention(owner.ap_id), mention(dave.ap_id)]),
                                  sender).object

    expect(object.mentioned_actors).to contain_exactly(owner, dave)
  end

  it 'records only the known accounts of a post delivered by a relay' do
    relay = create(:relay, :accepted)

    object = described_class.call(create_activity([mention(bob.ap_id), mention(unknown_uri)]), sender,
                                  preserve_relay_info: relay).object

    expect(object.mentioned_actors).to contain_exactly(bob)
    expect(resolve_jobs).to be_empty
  end

  it 'does not try to resolve accounts on a server the user blocks' do
    create(:domain_block, actor: owner, domain: 'far.example')

    object = described_class.call(create_activity([mention(unknown_uri), mention('https://near.example/users/erin')]),
                                  sender).object

    expect(resolve_jobs.pluck('arguments')).to eq([[object.id, 'https://near.example/users/erin']])
  end

  it 'does not try to resolve addresses on this server or other than http(s)' do
    local_unknown = "#{Rails.application.config.activitypub.base_url}/users/nobody"

    described_class.call(create_activity([mention(local_unknown), mention('acct:carol@far.example')]), sender)

    expect(resolve_jobs).to be_empty
  end
end
