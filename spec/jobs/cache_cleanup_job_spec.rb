# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CacheCleanupJob do
  def blob_with_key(key)
    ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new('x'), filename: 'e.png', content_type: 'image/png', key: key
    )
  end

  describe '#cleanup_unattached_local_media' do
    let(:owner) { create(:actor, local: true) }

    def run
      described_class.new.send(:cleanup_unattached_local_media)
    end

    it 'removes local media that stayed unattached for more than two days' do
      media = create(:media_attachment, actor: owner, updated_at: 3.days.ago)

      run

      expect(MediaAttachment.exists?(media.id)).to be false
    end

    it 'keeps recently unattached media' do
      media = create(:media_attachment, actor: owner, updated_at: 1.day.ago)

      run

      expect(MediaAttachment.exists?(media.id)).to be true
    end

    it 'keeps media attached to a status' do
      status = create(:activity_pub_object, actor: owner, local: true)
      media = create(:media_attachment, actor: owner, object: status, updated_at: 3.days.ago)

      run

      expect(MediaAttachment.exists?(media.id)).to be true
    end

    it 'keeps media waiting in a scheduled status' do
      media = create(:media_attachment, actor: owner, updated_at: 3.days.ago)
      create(:scheduled_status, actor: owner, media_attachment_ids: [media.id])

      run

      expect(MediaAttachment.exists?(media.id)).to be true
    end

    it 'keeps media that an edit history still refers to' do
      status = create(:activity_pub_object, actor: owner, local: true)
      media = create(:media_attachment, actor: owner, updated_at: 3.days.ago)
      create(:status_edit, object: status, media_ids: [media.id])

      run

      expect(MediaAttachment.exists?(media.id)).to be true
    end

    it 'keeps unattached media of remote accounts' do
      media = create(:media_attachment, actor: create(:actor, :remote), updated_at: 3.days.ago)

      run

      expect(MediaAttachment.exists?(media.id)).to be true
    end
  end

  describe '#cleanup_orphaned_blobs' do
    it 'purges an old orphaned cache/ blob (e.g. left by a failed R2 upload)' do
      blob = blob_with_key('cache/orphan-old')
      blob.update_column(:created_at, 8.days.ago)

      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be false
    end

    it 'keeps a recent orphaned cache/ blob (may still be attaching)' do
      blob = blob_with_key('cache/orphan-recent')

      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be true
    end

    it 'keeps an old but attached cache/ blob (successful emoji cache)' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/e.png')
      blob = blob_with_key('cache/attached')
      emoji.image.attach(blob)
      blob.update_column(:created_at, 8.days.ago)

      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be true
    end

    it 'still purges old orphaned img/ blobs (legacy prefix)' do
      blob = blob_with_key('img/orphan-old')
      blob.update_column(:created_at, 8.days.ago)

      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be false
    end

    %w[avatar header emoji thumb].each do |folder|
      it "purges an old orphaned #{folder}/ blob and keeps an attached one" do
        orphan = blob_with_key("#{folder}/orphan-old")
        attached = blob_with_key("#{folder}/in-use")
        create(:actor, local: true).header.attach(attached)
        ActiveStorage::Blob.where(id: [orphan.id, attached.id]).update_all(created_at: 8.days.ago)

        described_class.new.send(:cleanup_orphaned_blobs)

        expect(ActiveStorage::Blob.exists?(orphan.id)).to be false
        expect(ActiveStorage::Blob.exists?(attached.id)).to be true
      end
    end

    it 'purges an old orphaned blob whose key has no folder (an upload that was never attached)' do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('x'), filename: 'x.html', content_type: 'text/html')
      blob.update_column(:created_at, 8.days.ago)

      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be false
    end

    it 'keeps an old attached blob whose key has no folder' do
      emoji = create(:custom_emoji, :remote, image_url: 'https://remote.example.com/e.png')
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('x'), filename: 'e.png', content_type: 'image/png')
      emoji.image.attach(blob)
      blob.update_column(:created_at, 8.days.ago)

      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be true
    end

    it 'purges at most MAX_MEDIA_PURGE_PER_RUN orphaned blobs per run and logs how many it purged' do
      stub_const("#{described_class}::MAX_MEDIA_PURGE_PER_RUN", 2)
      blobs = Array.new(3) { |i| blob_with_key("cache/orphan-#{i}").tap { |b| b.update_column(:created_at, 8.days.ago) } }
      allow(Rails.logger).to receive(:info)

      described_class.new.send(:cleanup_orphaned_blobs)

      expect(ActiveStorage::Blob.where(id: blobs.map(&:id)).count).to eq(1)
      expect(Rails.logger).to have_received(:info).with('CacheCleanupJob: purged 2 orphaned blobs')
    end
  end

  describe '#cleanup_cached_remote_media' do
    def cached_media_aged(days, *traits)
      media = create(:media_attachment, *traits, processing_status: 'cached')
      media.update_column(:updated_at, days.days.ago)
      media
    end

    it 'purges at most MAX_MEDIA_PURGE_PER_RUN expired cached media per run' do
      stub_const("#{described_class}::MAX_MEDIA_PURGE_PER_RUN", 2)
      media = Array.new(3) { cached_media_aged(15) }

      described_class.new.send(:cleanup_cached_remote_media)

      expect(MediaAttachment.where(id: media.map(&:id), processing_status: 'pending').count).to eq(2)
    end

    it 'keeps media within the default 14-day retention period' do
      recent = cached_media_aged(10)
      old = cached_media_aged(15)

      described_class.new.send(:cleanup_cached_remote_media)

      expect(recent.reload.processing_status).to eq('cached')
      expect(old.reload.processing_status).to eq('pending')
    end

    it 'follows the configured retention period' do
      InstanceConfig.set('media_cache_retention_days', '30')
      media = cached_media_aged(20)

      described_class.new.send(:cleanup_cached_remote_media)

      expect(media.reload.processing_status).to eq('cached')
    end

    it 'keeps the thumbnail of a remote video so that its preview still shows' do
      media = cached_media_aged(15, :video)
      media.file.attach(io: StringIO.new('video'), filename: 'v.mp4', content_type: 'video/mp4')
      media.thumbnail.attach(io: StringIO.new('thumb'), filename: 't.jpg', content_type: 'image/jpeg')
      media.update_column(:updated_at, 15.days.ago)

      described_class.new.send(:cleanup_cached_remote_media)

      media.reload
      expect(media.file).not_to be_attached
      expect(media.thumbnail).to be_attached
    end

    it 'keeps files that cannot be fetched again because the media has no remote URL' do
      media = cached_media_aged(15)
      media.update_column(:remote_url, nil)

      described_class.new.send(:cleanup_cached_remote_media)

      expect(media.reload.processing_status).to eq('cached')
    end

    context 'when the media belongs to a remote status' do
      let(:owner) { create(:actor, local: true) }
      let(:remote_author) { create(:actor, :remote) }
      let(:other_remote_actor) { create(:actor, :remote) }
      let(:status) { create(:activity_pub_object, :remote, actor: remote_author) }
      let!(:media) do
        create(:media_attachment, actor: remote_author, object: status, processing_status: 'cached').tap do |record|
          record.file.attach(io: StringIO.new('image'), filename: 'i.jpg', content_type: 'image/jpeg')
          record.update_column(:updated_at, 15.days.ago)
        end
      end

      def run
        described_class.new.send(:cleanup_cached_remote_media)
      end

      def expect_file_kept
        expect(media.reload.processing_status).to eq('cached')
        expect(media.file).to be_attached
      end

      def expect_file_purged
        expect(media.reload.processing_status).to eq('pending')
        expect(media.file).not_to be_attached
      end

      it 'purges the file when nobody on this server interacted with the status' do
        run

        expect_file_purged
      end

      it 'keeps the file of a status that the owner favourited' do
        create(:favourite, actor: owner, object: status)

        run

        expect_file_kept
      end

      it 'keeps the file of a status that the owner bookmarked' do
        create(:bookmark, actor: owner, object: status)

        run

        expect_file_kept
      end

      it 'keeps the file of a status that the owner boosted' do
        create(:reblog, actor: owner, object: status)

        run

        expect_file_kept
      end

      it 'keeps the file of a status that the owner replied to' do
        create(:activity_pub_object, actor: owner, local: true, in_reply_to_ap_id: status.ap_id)

        run

        expect_file_kept
      end

      it 'keeps the file of a status that the owner quoted' do
        quoting = create(:activity_pub_object, actor: owner, local: true)
        create(:quote_post, actor: owner, object: quoting, quoted_object: status)

        run

        expect_file_kept
      end

      it 'keeps the file of a status that quotes a status of the owner' do
        quoted = create(:activity_pub_object, actor: owner, local: true)
        create(:quote_post, actor: remote_author, object: status, quoted_object: quoted)

        run

        expect_file_kept
      end

      it 'purges the file when only accounts on other servers interacted with the status' do
        create(:favourite, actor: other_remote_actor, object: status)
        create(:reblog, actor: other_remote_actor, object: status)
        create(:activity_pub_object, :remote, actor: other_remote_actor, in_reply_to_ap_id: status.ap_id)
        quoting = create(:activity_pub_object, :remote, actor: other_remote_actor)
        create(:quote_post, actor: other_remote_actor, object: quoting, quoted_object: status)
        quoted = create(:activity_pub_object, :remote, actor: other_remote_actor)
        create(:quote_post, actor: remote_author, object: status, quoted_object: quoted)

        run

        expect_file_purged
      end

      it 'purges the file once the owner has withdrawn the interaction' do
        favourite = create(:favourite, actor: owner, object: status)
        run
        expect_file_kept

        favourite.destroy!
        run

        expect_file_purged
      end

      it 'still purges the files of other statuses in the same run' do
        create(:bookmark, actor: owner, object: status)
        other_status = create(:activity_pub_object, :remote, actor: remote_author)
        other_media = create(:media_attachment, actor: remote_author, object: other_status, processing_status: 'cached')
        other_media.update_column(:updated_at, 15.days.ago)

        run

        expect_file_kept
        expect(other_media.reload.processing_status).to eq('pending')
      end
    end
  end

  it 'still removes orphaned blobs when cleaning up cached media fails' do
    blob = blob_with_key('cache/orphan-after-failure')
    blob.update_column(:created_at, 8.days.ago)
    job = described_class.new
    allow(job).to receive(:cleanup_cached_remote_media).and_raise(StandardError, 'storage unavailable')

    job.perform

    expect(ActiveStorage::Blob.exists?(blob.id)).to be false
  end

  it 'is scheduled hourly as a recurring task in production' do
    recurring = YAML.load_file(Rails.root.join('config/recurring.yml'), aliases: true)

    expect(recurring.dig('production', 'cache_cleanup')).to include('class' => 'CacheCleanupJob', 'schedule' => 'every hour')
  end

  it 'never runs two cleanups at the same time' do
    expect(described_class.concurrency_limit).to eq(1)
    expect(described_class.concurrency_duration).to be >= 1.hour
  end
end
