# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投票に入れた票(Create)の宛先。MastodonのActivityPub::VoteSerializerと同じく、
# 活動(Create)と票(Note)の両方の to に投票の作者を入れる
RSpec.describe ActivityBuilders::VoteActivityBuilder do
  let(:voter) { create(:actor) }
  let(:poll_author) { create(:actor, :remote) }
  let(:poll_post) { create(:activity_pub_object, :remote, actor: poll_author) }
  let(:activity) do
    create(:activity, actor: voter, activity_type: 'Create', target_ap_id: poll_post.ap_id,
                      object_ap_id: poll_post.ap_id, raw_data: { vote_choice: 0, vote_name: 'Yes' }.to_json)
  end

  it 'addresses both the Create and the vote to the author of the poll' do
    data = described_class.new(activity).build

    expect(data).to include('type' => 'Create', 'actor' => voter.ap_id, 'to' => poll_author.ap_id)
    expect(data['object']).to include('type' => 'Note', 'name' => 'Yes', 'inReplyTo' => poll_post.ap_id,
                                      'to' => poll_author.ap_id)
  end
end
