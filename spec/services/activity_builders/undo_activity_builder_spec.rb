# frozen_string_literal: true

require 'rails_helper'

# 取り消し(Undo)には、取り消す活動を元のidのまま埋め込む(Mastodonと同じ)。
# idの文字列だけでは、受け取った側が何の取り消しかを確かめられない
RSpec.describe ActivityBuilders::UndoActivityBuilder do
  let(:actor) { create(:actor, local: true) }
  let(:author) { create(:actor, :remote) }
  let(:status) { create(:activity_pub_object, :remote, actor: author) }

  def sent_data(activity)
    SendActivityJob.new.send(:build_activity_data, activity)
  end

  before do
    allow_any_instance_of(StatusActionOrganizer).to receive(:enqueue_send_activity)
  end

  it 'embeds the Follow with its original id when unfollowing' do
    follow = create(:follow, :accepted, actor: actor, target_actor: author)
    follow_id = follow.follow_activity_ap_id

    follow.unfollow!
    undo = Activity.where(activity_type: 'Undo', actor: actor).sole

    expect(sent_data(undo)).to include(
      'type' => 'Undo',
      'actor' => actor.ap_id,
      'object' => { 'id' => follow_id, 'type' => 'Follow', 'actor' => actor.ap_id, 'object' => author.ap_id }
    )
  end

  it 'embeds the Like with its original id when unfavouriting' do
    like = StatusActionOrganizer.call(actor, action_type: 'like', status: status).activity

    undo = StatusActionOrganizer.call(actor, action_type: 'undo_like', status: status).activity

    expect(sent_data(undo)).to include(
      'type' => 'Undo',
      'object' => { 'id' => like.ap_id, 'type' => 'Like', 'actor' => actor.ap_id, 'object' => status.ap_id }
    )
    expect(Activity.exists?(ap_id: like.ap_id)).to be false
  end

  it 'embeds the Announce with its original id and audience when unboosting' do
    announce = StatusActionOrganizer.call(actor, action_type: 'announce', status: status).activity
    announce_data = sent_data(announce)

    undo = StatusActionOrganizer.call(actor, action_type: 'undo_announce', status: status).activity
    data = sent_data(undo)

    expect(data['object']).to include(
      'id' => announce.ap_id,
      'type' => 'Announce',
      'actor' => actor.ap_id,
      'object' => status.ap_id,
      'to' => announce_data['to'],
      'cc' => announce_data['cc']
    )
    expect(data['object']).not_to have_key('@context')
    expect(data['to']).to eq(announce_data['to'])
    expect(Activity.exists?(ap_id: announce.ap_id)).to be false
  end

  it 'serves the same embedded activity from the activity endpoint' do
    like = StatusActionOrganizer.call(actor, action_type: 'like', status: status).activity
    undo = StatusActionOrganizer.call(actor, action_type: 'undo_like', status: status).activity

    served = ActivitiesController.new.send(:build_activity_data, undo)

    expect(served['object']).to include('id' => like.ap_id, 'type' => 'Like')
  end

  it 'falls back to the id when the Undo does not carry the undone activity' do
    undo = create(:activity, activity_type: 'Undo', actor: actor, target_ap_id: 'https://test.example/1')

    expect(sent_data(undo)['object']).to eq('https://test.example/1')
  end
end
