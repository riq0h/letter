# frozen_string_literal: true

require 'rails_helper'

# 配送の結果の記録や送り直しの登録に失敗しても(ロックの競合など)、配送の流れは続ける
# - 送り直し(RedeliverActivityJob)は、次の送り直しを予定に入れる
# - 配送(SendActivityJob)は、ジョブをやり直して同じ宛先に送り直さない
RSpec.describe 'Delivery when the result cannot be recorded' do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  let(:actor) { create(:actor) }
  let(:inbox) { 'https://remote.example/inbox' }
  let(:sender) { instance_double(ActivitySender) }
  let(:lock_error) { ActiveRecord::StatementTimeout.new('SQLite3::BusyException: database is locked') }

  before { allow(ActivitySender).to receive(:new).and_return(sender) }

  it 'schedules the next redelivery even when the failure cannot be recorded' do
    payload = { 'id' => "#{actor.ap_id}#follows/1", 'type' => 'Follow', 'actor' => actor.ap_id, 'object' => 'https://remote.example/users/bob' }
    allow(sender).to receive(:send_activity).and_return({ success: false, code: 503, error: '503 - busy' })
    allow(UnavailableServer).to receive(:record_failure).and_raise(lock_error)

    expect { RedeliverActivityJob.perform_now(payload, inbox, actor.id, 2) }
      .to have_enqueued_job(RedeliverActivityJob).with(payload, inbox, actor.id, 3)
  end

  it 'does not deliver again when the finished delivery cannot be recorded' do
    activity = create(:activity, actor: actor)
    allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })
    allow_any_instance_of(Activity).to receive(:update!).and_raise(lock_error)

    expect { SendActivityJob.perform_now(activity.id, [inbox]) }.not_to have_enqueued_job(SendActivityJob)

    expect(sender).to have_received(:send_activity).once
  end

  it 'does not deliver again when the redelivery of a failed inbox cannot be scheduled' do
    activity = create(:activity, actor: actor)
    delivered_inbox = 'https://other.example/inbox'
    allow(sender).to receive(:send_activity) do |target_inbox:, **|
      target_inbox == inbox ? { success: false, code: 503, error: '503 - busy' } : { success: true, code: 202 }
    end
    allow(RedeliverActivityJob).to receive(:schedule).and_raise(lock_error)

    expect { SendActivityJob.perform_now(activity.id, [inbox, delivered_inbox]) }.not_to have_enqueued_job(SendActivityJob)

    expect(RedeliverActivityJob).to have_received(:schedule).with(anything, inbox, anything).at_least(:once)
    expect(sender).to have_received(:send_activity).twice
  end
end
