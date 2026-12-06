# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoteStatusCleanupJob do
  let(:stranger) { create(:actor, :remote) }
  let!(:status) do
    time = 400.days.ago
    create(:activity_pub_object, :remote, actor: stranger, id: Letter::Snowflake.generate_at(time),
                                          published_at: time, created_at: time)
  end

  before { create(:actor, local: true) }

  it 'removes nothing while no retention period is set' do
    described_class.perform_now

    expect(ActivityPubObject.exists?(status.id)).to be true
  end

  it 'removes nothing when the setting is not a number' do
    InstanceConfig.set('content_cache_retention_days', 'abc')

    described_class.perform_now

    expect(ActivityPubObject.exists?(status.id)).to be true
  end

  it 'removes unreferenced remote statuses older than the configured period' do
    InstanceConfig.set('content_cache_retention_days', '180')

    described_class.perform_now

    expect(ActivityPubObject.exists?(status.id)).to be false
  end

  it 'keeps statuses within the configured period' do
    InstanceConfig.set('content_cache_retention_days', '500')

    described_class.perform_now

    expect(ActivityPubObject.exists?(status.id)).to be true
  end
end
