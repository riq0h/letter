# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントのプロフィールを開いたとき(?pinned=true)の、ピン留めの取り直し
RSpec.describe AccountStatusesQuery do
  include ActiveSupport::Testing::TimeHelpers

  let(:account) do
    create(:actor, :remote, username: 'alice', ap_id: 'https://remote.example.com/users/alice',
                            featured_url: 'https://remote.example.com/users/alice/collections/featured')
  end
  let(:featured_url) { account.featured_url }

  def view_pins
    described_class.new(account, nil).pinned_only.map { |pin| pin.object.ap_id }
  end

  def serve_collection(*items)
    allow(ActivityPubHttpClient).to receive(:fetch_object).with(featured_url)
                                                          .and_return('id' => featured_url, 'type' => 'OrderedCollection',
                                                                      'orderedItems' => items)
  end

  def stored_note(number)
    create(:activity_pub_object, :note, actor: account, local: false,
                                        ap_id: "https://remote.example.com/users/alice/statuses/#{number}")
  end

  # 前回の取り直しから1日以上たったピン留め
  def old_pin(status, position)
    create(:pinned_status, actor: account, object: status, position: position, updated_at: 2.days.ago)
  end

  before do
    # 取り直した時刻を覚えておけるよう、値を保存するキャッシュにする
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(ActivityPubHttpClient).to receive_messages(fetch_object: nil, fetch_verified: nil)
  end

  # 記録が無いときも、このリクエストの中では取りに行かず、ジョブに任せる
  context 'when the account has no pin records' do
    it 'shows no pins on the first view and fetches them in a job' do
      own = stored_note(1)
      serve_collection(own.ap_id)

      expect { expect(view_pins).to be_empty }.to have_enqueued_job(UpdatePinPostsJob).with(account.id)
      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)

      UpdatePinPostsJob.perform_now(account.id)
      expect(view_pins).to eq([own.ap_id])
    end

    it 'queues the job for a collection without pins once a day, not on every view' do
      serve_collection

      expect { 2.times { expect(view_pins).to be_empty } }.to have_enqueued_job(UpdatePinPostsJob).once
      UpdatePinPostsJob.perform_now(account.id)

      expect { view_pins }.not_to have_enqueued_job(UpdatePinPostsJob)
      travel(25.hours) { expect { view_pins }.to have_enqueued_job(UpdatePinPostsJob).once }
    end

    it 'retries a failed fetch after an hour, not on every view' do
      failed_at = Time.current
      view_pins
      UpdatePinPostsJob.perform_now(account.id)

      travel_to(failed_at + 59.minutes) { expect { view_pins }.not_to have_enqueued_job(UpdatePinPostsJob) }
      travel_to(failed_at + 61.minutes) { expect { view_pins }.to have_enqueued_job(UpdatePinPostsJob).once }
    end
  end

  # 記録があれば今の記録をそのまま返し、取り直しはジョブに任せる
  context 'when the account has pin records' do
    let(:kept) { stored_note(1) }
    let(:unpinned) { stored_note(2) }
    let(:added) { stored_note(3) }
    let!(:kept_pin) { old_pin(kept, 0) }

    before { old_pin(unpinned, 1) }

    it 'shows the current pins without fetching, and refreshes them in a job once a day' do
      serve_collection(added.ap_id)

      expect { expect(view_pins).to contain_exactly(kept.ap_id, unpinned.ap_id) }
        .to have_enqueued_job(UpdatePinPostsJob).with(account.id)
      expect { view_pins }.not_to have_enqueued_job(UpdatePinPostsJob)
      expect(ActivityPubHttpClient).not_to have_received(:fetch_object)
    end

    it 'shows the changed pins after the job has run, keeping the records that stay' do
      serve_collection(added.ap_id, kept.ap_id)
      view_pins

      UpdatePinPostsJob.perform_now(account.id)

      expect(view_pins).to contain_exactly(kept.ap_id, added.ap_id)
      expect(account.pinned_statuses.reload).to include(kept_pin)
    end

    it 'shows no pins after the job finds that every pin has been removed' do
      serve_collection
      view_pins

      UpdatePinPostsJob.perform_now(account.id)

      expect(view_pins).to be_empty
    end

    it 'keeps the pins when the job cannot fetch them, and tries again after an hour' do
      failed_at = Time.current
      view_pins
      UpdatePinPostsJob.perform_now(account.id)

      travel_to(failed_at + 59.minutes) do
        expect { expect(view_pins).to contain_exactly(kept.ap_id, unpinned.ap_id) }
          .not_to have_enqueued_job(UpdatePinPostsJob)
      end
      travel_to(failed_at + 61.minutes) do
        expect { view_pins }.to have_enqueued_job(UpdatePinPostsJob).with(account.id)
      end
    end
  end
end
