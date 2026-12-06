# frozen_string_literal: true

require 'rails_helper'

# 2つのクライアントが同時に既読位置を送ったとき。このリクエストが既読位置を読んでから書くまでの間に、
# ほかのクライアントが位置を進めたり、初めてのマーカーを作ったりしても、巻き戻さず、エラーにもしない
RSpec.describe Api::V1::MarkersController, type: :controller do
  let(:user) { create(:actor, local: true) }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Test App', redirect_uri: 'https://localhost', confidential: false)
  end
  let(:access_token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, application: application,
                                    scopes: 'read write', expires_in: 2.hours)
  end

  before { request.headers['Authorization'] = "Bearer #{access_token.token}" }

  def marker_value
    Marker.find_by(actor: user, timeline: 'notifications')&.last_read_id
  end

  # このリクエストが初めてマーカーの表を読んだ直後に、ほかのクライアントの送った既読位置(value)が確定する
  def with_another_client_writing_after_first_read(value, &)
    written = false
    callback = lambda do |*, payload|
      next if written || payload[:name] == 'SCHEMA' || !payload[:sql].match?(/SELECT .*FROM "markers"/)

      written = true
      Marker.upsert({ actor_id: user.id, timeline: 'notifications', last_read_id: value, version: 1 },
                    unique_by: %i[actor_id timeline])
    end
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &)
  end

  it 'does not move the position back over one another client advanced meanwhile' do
    Marker.create!(actor: user, timeline: 'notifications', last_read_id: '100', version: 1)

    with_another_client_writing_after_first_read('300') do
      post :create, params: { notifications: { last_read_id: '200' } }
    end

    expect(response).to have_http_status(:ok)
    expect(marker_value).to eq('300')
  end

  it 'saves the first position even when another client creates the marker meanwhile' do
    with_another_client_writing_after_first_read('300') do
      post :create, params: { notifications: { last_read_id: '200' } }
    end

    expect(response).to have_http_status(:ok)
    expect(marker_value).to eq('300')
    expect(Marker.where(actor: user, timeline: 'notifications').count).to eq(1)
  end

  it 'still advances the position and counts the version up' do
    Marker.create!(actor: user, timeline: 'notifications', last_read_id: '100', version: 3)

    post :create, params: { notifications: { last_read_id: '200' } }

    expect(response.parsed_body['notifications']).to include('last_read_id' => '200', 'version' => 4)
  end
end
