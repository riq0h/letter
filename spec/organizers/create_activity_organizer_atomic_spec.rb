# frozen_string_literal: true

require 'rails_helper'

# 受信した投稿は、付くものの一部が保存できない形でも、残りを付けて保存し、ホームに入れる
RSpec.describe CreateActivityOrganizer do
  include ActiveJob::TestHelper

  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:activity) do
    { 'type' => 'Create', 'actor' => sender.ap_id,
      'object' => { 'id' => 'https://remote.example/notes/1', 'type' => 'Question', 'attributedTo' => sender.ap_id,
                    'content' => '<p>Tea?</p>', 'published' => Time.current.iso8601,
                    'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                    'oneOf' => [{ 'name' => 'Only one' }], 'quoteUrl' => quoted.ap_id,
                    'tag' => [{ 'type' => 'Mention', 'href' => owner.ap_id }] } }
  end
  let(:quoted) { create(:activity_pub_object, actor: owner) }

  before { create(:follow, :accepted, actor: owner, target_actor: sender) }

  it 'drops only an invalid poll: the quote is recorded and the post reaches the home timeline' do
    result = described_class.call(activity, sender)

    expect(result).to be_success
    expect(result.object.poll).to be_nil
    expect(result.object.mentioned_actors).to eq([owner])
    expect(QuotePost.find_by(object: result.object, quoted_object: quoted)).to be_present
    expect(HomeFeedEntry.where(object_id: result.object.id.to_s)).to exist
  end
end
