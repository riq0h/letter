# frozen_string_literal: true

require 'rails_helper'

# 設定画面からのリレーの削除。届いた投稿の印を外すのに時間がかかるので、要求の中では消さずジョブに任せる
RSpec.describe 'Deleting a relay on the config page', type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:actor, password: 'correct-horse-battery') }
  let(:sender) { instance_double(ActivitySender, send_activity: { success: true, code: 202 }) }

  before do
    allow(ActivitySender).to receive(:new).and_return(sender)
    post '/login', params: { username: user.username, password: 'correct-horse-battery' }
  end

  it 'stops the subscription at once and leaves the removal to a job' do
    relay = create(:relay, :accepted)
    relay_post = create(:activity_pub_object, :note, :remote, actor: create(:actor, :remote))
    relay_post.update_column(:relay_id, relay.id)

    delete "/config/relays/#{relay.id}"

    expect(response).to redirect_to('/config/relays')
    expect(flash[:notice]).to eq(I18n.t('relays.deletion_started'))
    expect(relay.reload).to be_idle
    expect(DestroyRelayJob).to have_been_enqueued.with(relay.id)

    perform_enqueued_jobs(only: DestroyRelayJob)

    expect(Relay.exists?(relay.id)).to be(false)
    expect(relay_post.reload.relay_id).to be_nil
  end
end
