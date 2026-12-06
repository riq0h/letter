# frozen_string_literal: true

require 'rails_helper'

# 票は署名した送信者のものとして、自サーバの投票にだけ数える(Mastodonと同じ)
RSpec.describe CreateActivityOrganizer do
  let(:sender) { create(:actor, :remote, domain: 'voter.example', ap_id: 'https://voter.example/users/voter') }
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:question) { create(:activity_pub_object, actor: owner, object_type: 'Question', ap_id: 'https://letter.test/posts/poll1') }

  before do
    create(:poll, object: question)
    create(:follow, :accepted, actor: owner, target_actor: sender)
  end

  def vote(name: 'Option 1', attributed_to: sender.ap_id, in_reply_to: question.ap_id, id: 'https://voter.example/notes/vote1',
           content: nil)
    object = { 'id' => id, 'type' => 'Note', 'name' => name, 'inReplyTo' => in_reply_to }
    object['attributedTo'] = attributed_to if attributed_to
    object['content'] = content if content
    described_class.call({ 'type' => 'Create', 'object' => object }, sender)
  end

  it 'counts the vote for the sender and the chosen option, without storing it as a post' do
    expect { vote(name: 'Option 2') }.to change(PollVote, :count).by(1)

    expect(PollVote.last).to have_attributes(actor: sender, poll: Poll.find_by(object: question), choice: 1)
    expect(ActivityPubObject.find_by(ap_id: 'https://voter.example/notes/vote1')).to be_nil
  end

  it 'counts a vote without attributedTo for the sender' do
    expect { vote(attributed_to: nil) }.to change(PollVote, :count).by(1)

    expect(PollVote.last.actor).to eq(sender)
  end

  it 'does not count a vote in the name of another account on another server' do
    other = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/someone')

    expect { vote(attributed_to: other.ap_id) }.not_to change(PollVote, :count)
  end

  it 'does not count a vote in the name of the local user' do
    expect { vote(attributed_to: owner.ap_id) }.not_to change(PollVote, :count)
  end

  it 'does not count a vote in the name of another account on the same server' do
    neighbour = create(:actor, :remote, domain: 'voter.example', ap_id: 'https://voter.example/users/neighbour')

    expect { vote(attributed_to: neighbour.ap_id) }.not_to change(PollVote, :count)
  end

  context 'when the poll is on another server' do
    let(:remote_question) do
      create(:activity_pub_object, :remote, object_type: 'Question', ap_id: 'https://poll.example/posts/poll2')
    end

    before { create(:poll, object: remote_question) }

    it 'neither counts the vote nor stores it as a post' do
      expect { vote(in_reply_to: remote_question.ap_id) }.not_to change(PollVote, :count)
      expect(ActivityPubObject.find_by(ap_id: 'https://voter.example/notes/vote1')).to be_nil
    end

    it 'stores a reply with text as a normal reply even if its name matches an option' do
      vote(in_reply_to: remote_question.ap_id, id: 'https://voter.example/notes/reply2', content: '<p>I chose this</p>')

      expect(ActivityPubObject.find_by(ap_id: 'https://voter.example/notes/reply2')).to be_present
    end
  end

  it 'does not count a vote on a poll that has ended' do
    Poll.find_by(object: question).update!(expires_at: 1.minute.ago)

    expect { vote }.not_to change(PollVote, :count)
  end

  it 'stores a named reply that matches no option as a normal reply' do
    result = vote(name: 'Not an option', id: 'https://voter.example/notes/reply1', content: '<p>Not an option</p>')

    expect(PollVote.count).to eq(0)
    expect(result.object).to be_present
    expect(ActivityPubObject.find_by(ap_id: 'https://voter.example/notes/reply1')).to be_present
  end
end
