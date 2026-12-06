# frozen_string_literal: true

require 'rails_helper'

# ジョブの表は別のデータベース(queue)にあり、積んだ時点で確定する。トランザクションの中で積んだジョブを
# 確定前にワーカーが取り出すと、まだ見えない記録を読めずに捨ててしまう。
# トランザクションの中で積まれたジョブは、確定してから積み、巻き戻したときは積まない
RSpec.describe ApplicationJob do
  let(:local) { create(:actor) }
  let(:remote) { create(:actor, :remote) }

  def queued(job_class)
    enqueued_jobs.count { |job| job[:job] == job_class }
  end

  it 'queues the delivery of a follow only after the follow is committed' do
    queued_before_commit = nil

    ActiveRecord::Base.transaction do
      create(:follow, actor: local, target_actor: remote)
      queued_before_commit = queued(SendFollowJob)
    end

    expect(queued_before_commit).to eq(0)
    expect(queued(SendFollowJob)).to eq(1)
  end

  it 'queues the delivery of an unfollow only after the unfollow is committed' do
    follow = create(:follow, :accepted, actor: local, target_actor: remote)
    clear_enqueued_jobs
    queued_before_commit = nil

    ActiveRecord::Base.transaction do
      follow.unfollow!
      queued_before_commit = queued(SendActivityJob)
    end

    expect(queued_before_commit).to eq(0)
    expect(queued(SendActivityJob)).to eq(1)
  end

  it 'does not queue the delivery of a follow that was rolled back' do
    ActiveRecord::Base.transaction do
      create(:follow, actor: local, target_actor: remote)
      raise ActiveRecord::Rollback
    end

    expect(queued(SendFollowJob)).to eq(0)
    expect(Follow.count).to eq(0)
  end
end
