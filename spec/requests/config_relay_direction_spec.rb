# frozen_string_literal: true

require 'rails_helper'

# 設定画面でリレーの向き(双方向・送るだけ)を変える。購読はそのままで、リレーには何も送らない
RSpec.describe 'Changing the direction of a relay on the config page', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, password: 'correct-horse-battery') }
  let(:sender) { instance_double(ActivitySender, send_activity: { success: true, code: 202 }) }
  let!(:relay) { create(:relay, :accepted, inbox_url: 'https://relay.example/inbox') }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  def change_direction(direction)
    patch "/config/relays/#{relay.id}", params: { action_type: 'direction', direction: direction }
  end

  it 'lists a relay as two-way unless it has been changed, and offers to make it send only' do
    get '/config/relays'

    expect(relay.direction).to eq('bidirectional')
    expect(response.body).to include('向き: 双方向')
    expect(response.body).to include('送るだけにする')
  end

  it 'makes the relay send only without subscribing again' do
    follow_activity_id = relay.follow_activity_id

    expect { change_direction('broadcast') }.not_to have_enqueued_job

    expect(response).to redirect_to('/config/relays')
    expect(flash[:notice]).to eq(I18n.t('relays.direction_changed.broadcast'))
    expect(relay.reload.direction).to eq('broadcast')
    expect(relay).to be_accepted
    expect(relay.follow_activity_id).to eq(follow_activity_id)
    expect(sender).not_to have_received(:send_activity)

    get '/config/relays'
    expect(response.body).to include('向き: 送るだけ')
    expect(response.body).to include('双方向にする')
  end

  it 'makes a send-only relay two-way again' do
    relay.update!(direction: 'broadcast')

    change_direction('bidirectional')

    expect(flash[:notice]).to eq(I18n.t('relays.direction_changed.bidirectional'))
    expect(relay.reload.direction).to eq('bidirectional')
  end

  it 'keeps the direction when asked for one that does not exist' do
    change_direction('receive_only')

    expect(flash[:alert]).to eq(I18n.t('relays.invalid_direction'))
    expect(relay.reload.direction).to eq('bidirectional')
  end
end
