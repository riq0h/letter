# frozen_string_literal: true

require 'rails_helper'

# outboxのページの端: 項目の無いページと、min_id で新しい方へ進むページ
RSpec.describe 'Outbox pages', type: :request do
  let(:actor) { create(:actor, username: 'owner', local: true) }
  let(:ap_headers) { { 'Accept' => 'application/activity+json' } }

  def create_activities(count)
    Array.new(count) do
      object = create(:activity_pub_object, actor: actor, visibility: 'public', local: true)
      Activity.find_by(object_ap_id: object.ap_id, activity_type: 'Create')
    end
  end

  def page
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  it 'serves an empty page without links when the last page was exactly full' do
    oldest = create_activities(OutboxController::PAGE_SIZE).first

    get "/users/#{actor.username}/outbox", params: { page: true, max_id: oldest.id }, headers: ap_headers

    expect(response).to have_http_status(:ok)
    expect(page['orderedItems']).to eq([])
    expect(page.keys).not_to include('next', 'prev')
  end

  it 'returns the page right after min_id, so that the last page holds the oldest items' do
    activities = create_activities(OutboxController::PAGE_SIZE + 5)

    get "/users/#{actor.username}/outbox", params: { page: true, min_id: 0 }, headers: ap_headers

    ids = page['orderedItems'].pluck('id')
    expect(ids.size).to eq(OutboxController::PAGE_SIZE)
    expect(ids.last).to eq(activities.first.ap_id)
    expect(ids).not_to include(activities.last.ap_id)
  end
end
