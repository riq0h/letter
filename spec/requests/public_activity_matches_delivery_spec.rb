# frozen_string_literal: true

require 'rails_helper'

# /activities/:id とoutboxで公開するアクティビティは、相手のサーバへ送ったものと同じ内容にする
RSpec.describe 'Activities served to other servers', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:author) { create(:actor, :remote) }
  let(:headers) { { 'Accept' => 'application/activity+json' } }
  let(:body) { JSON.parse(response.body) } # rubocop:disable Rails/ResponseParsedBody

  def delivered(activity)
    JSON.parse(SendActivityJob.new.send(:build_activity_data, activity).to_json)
  end

  it 'serves a boost with the same audience and mention as the delivered one' do
    boosted = create(:activity_pub_object, :note, :remote, actor: author)
    announce = create(:activity, actor: owner, activity_type: 'Announce', local: true, object: nil,
                                 target_ap_id: boosted.ap_id, published_at: Time.current)

    get "/activities/#{announce.id}", headers: headers

    expect(response).to have_http_status(:ok)
    expect(body).to eq(delivered(announce))
    expect(body['cc']).to include(author.ap_id)
    expect(body['tag']).to include(include('type' => 'Mention', 'href' => author.ap_id))
  end

  it 'serves an edit with the same context as the delivered one' do
    note = create(:activity_pub_object, :note, actor: owner, visibility: 'public')
    update = create(:activity, actor: owner, activity_type: 'Update', local: true, object: note,
                               target_ap_id: note.ap_id, published_at: Time.current)

    get "/activities/#{update.id}", headers: headers

    expect(body).to eq(delivered(update))
  end

  it 'does not serve a vote cast on a public poll' do
    poll_post = create(:activity_pub_object, :note, :remote, actor: author, visibility: 'public')
    vote = create(:activity, actor: owner, activity_type: 'Create', local: true, object: nil,
                             target_ap_id: poll_post.ap_id, published_at: Time.current,
                             raw_data: { vote_choice: 0, vote_name: 'Yes' }.to_json)

    get "/activities/#{vote.id}", headers: headers

    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include('Yes')
  end

  it 'lists the posts in the outbox as they were delivered' do
    note = create(:activity_pub_object, :note, actor: owner, visibility: 'public')
    create_activity = Activity.find_by(object: note, activity_type: 'Create') ||
                      create(:activity, actor: owner, activity_type: 'Create', local: true, object: note,
                                        target_ap_id: note.ap_id, published_at: Time.current)

    get "/users/#{owner.username}/outbox", params: { page: true }, headers: headers

    expect(body['orderedItems']).to include(delivered(create_activity))
  end
end
