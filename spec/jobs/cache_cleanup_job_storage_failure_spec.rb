# frozen_string_literal: true

require 'rails_helper'

# ストレージ(R2)のオブジェクトを消せなかったときは、データベースの行を残し、後の回で消し直す。
# 行だけが消えて、どこからも指されないオブジェクトがストレージに残ることがない
RSpec.describe CacheCleanupJob do
  include ActiveJob::TestHelper

  let(:storage) { ActiveStorage::Blob.service }

  def blob_with_key(key)
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new('x'), filename: 'e.png', content_type: 'image/png', key: key)
  end

  def storage_refuses_deletes
    allow(storage).to receive(:delete).and_raise(StandardError, 'storage is unreachable')
  end

  def storage_accepts_deletes
    allow(storage).to receive(:delete).and_call_original
  end

  describe 'expired cached remote media' do
    let(:media) do
      create(:media_attachment, processing_status: 'cached').tap do |record|
        record.file.attach(blob_with_key('cache/expired'))
        record.update_column(:updated_at, 15.days.ago)
      end
    end

    def run
      described_class.new.send(:cleanup_cached_remote_media)
    end

    it 'can be fetched again while the storage refuses the delete, and its file is purged by a later cleanup' do
      blob = media.file.blob
      storage_refuses_deletes

      run

      expect(media.reload.processing_status).to eq('pending')
      expect(media.file).not_to be_attached
      expect(ActiveStorage::Blob.exists?(blob.id)).to be true
      expect(storage.exist?(blob.key)).to be true

      storage_accepts_deletes
      blob.update_column(:created_at, 8.days.ago)
      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be false
      expect(storage.exist?(blob.key)).to be false
    end

    it 'gives up for this run after failures in a row instead of trying every file' do
      stub_const("#{described_class}::MAX_PURGE_FAILURES_PER_STAGE", 2)
      media
      2.times do |i|
        create(:media_attachment, processing_status: 'cached').tap do |record|
          record.file.attach(blob_with_key("cache/expired-#{i}"))
          record.update_column(:updated_at, 15.days.ago)
        end
      end
      storage_refuses_deletes

      run

      expect(storage).to have_received(:delete).twice
    end
  end

  describe 'orphaned blobs' do
    def run
      described_class.new.send(:cleanup_orphaned_blobs)
    end

    it 'keeps the record of a blob the storage refused to delete, and purges it on a later run' do
      blob = blob_with_key('cache/orphan')
      blob.update_column(:created_at, 8.days.ago)
      storage_refuses_deletes

      run

      expect(ActiveStorage::Blob.exists?(blob.id)).to be true

      storage_accepts_deletes
      run

      expect(ActiveStorage::Blob.exists?(blob.id)).to be false
      expect(storage.exist?(blob.key)).to be false
    end

    it 'keeps going when failures are separated by successes' do
      stub_const("#{described_class}::MAX_PURGE_FAILURES_PER_STAGE", 2)
      blobs = %w[stuck-a fine-a stuck-b fine-b stuck-c fine-c].map { |name| blob_with_key("cache/#{name}") }
      ActiveStorage::Blob.where(id: blobs.map(&:id)).update_all(created_at: 8.days.ago)
      allow(storage).to receive(:delete).and_wrap_original do |original, key|
        raise StandardError, 'storage is unreachable' if key.include?('stuck')

        original.call(key)
      end

      run

      expect(ActiveStorage::Blob.where(id: blobs.map(&:id)).pluck(:key)).to match_array(%w[cache/stuck-a cache/stuck-b cache/stuck-c])
    end

    it 'keeps the file and the record when the resized copies could not be removed' do
      blob = blob_with_key('cache/with-variants')
      blob.update_column(:created_at, 8.days.ago)
      allow(storage).to receive(:delete_prefixed).and_raise(StandardError, 'storage is unreachable')

      run

      expect(ActiveStorage::Blob.exists?(blob.id)).to be true
      expect(storage.exist?(blob.key)).to be true
    end

    it 'purges the file of removed media whose background purge failed' do
      media = create(:media_attachment, actor: create(:actor, local: true))
      blob = blob_with_key('img/removed')
      media.file.attach(blob)
      storage_refuses_deletes

      perform_enqueued_jobs(only: ActiveStorage::PurgeJob) do
        expect { media.destroy }.to raise_error(StandardError, 'storage is unreachable')
      end

      expect(ActiveStorage::Blob.exists?(blob.id)).to be true
      expect(storage.exist?(blob.key)).to be true

      storage_accepts_deletes
      blob.update_column(:created_at, 8.days.ago)
      run

      expect(ActiveStorage::Blob.exists?(blob.id)).to be false
      expect(storage.exist?(blob.key)).to be false
    end
  end

  it 'does not delete the file of a blob that is still attached' do
    blob = blob_with_key('header/in-use')
    create(:actor, local: true).header.attach(blob)

    blob.purge

    expect(ActiveStorage::Blob.exists?(blob.id)).to be true
    expect(storage.exist?(blob.key)).to be true
  end
end
