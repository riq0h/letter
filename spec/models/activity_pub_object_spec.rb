# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPubObject, type: :model do
  describe 'associations' do
    it { is_expected.to belong_to(:actor) }
    it { is_expected.to have_many(:activities).dependent(:destroy) }
    it { is_expected.to have_many(:favourites).dependent(:destroy) }
    it { is_expected.to have_many(:reblogs).dependent(:destroy) }
    it { is_expected.to have_many(:media_attachments).dependent(:destroy) }
    it { is_expected.to have_many(:mentions).dependent(:destroy) }
    it { is_expected.to have_many(:bookmarks).dependent(:destroy) }
  end

  describe 'validations' do
    let(:object) { build(:activity_pub_object) }

    it 'sets published_at automatically on creation' do
      object = build(:activity_pub_object, published_at: nil)
      expect { object.valid? }.to change { object.published_at }.from(nil)
    end

    context 'when content is required' do
      it 'requires content for Note objects' do
        object = build(:activity_pub_object, object_type: 'Note', content: nil)
        expect(object).not_to be_valid
        expect(object.errors[:content]).to include("can't be blank")
      end

      it 'does not require content for objects with media' do
        object = build(:activity_pub_object, content: nil)
        media = build(:media_attachment, object: object, actor: object.actor)
        object.media_attachments = [media]
        expect(object).to be_valid
      end
    end
  end

  describe 'scopes' do
    let!(:local_object) { create(:activity_pub_object, local: true) }
    let!(:remote_object) { create(:activity_pub_object, :remote) }
    let!(:note) { create(:activity_pub_object, object_type: 'Note') }
    let!(:article) { create(:activity_pub_object, :article) }

    it '.local returns only local objects' do
      local_objects = described_class.local
      expect(local_objects).to include(local_object, note, article)
      expect(local_objects).not_to include(remote_object)
    end

    it '.remote returns only remote objects' do
      remote_objects = described_class.remote
      expect(remote_objects).to include(remote_object)
      expect(remote_objects).not_to include(local_object, note, article)
    end

    it '.public_posts returns only public objects' do
      public_object = create(:activity_pub_object, visibility: 'public')
      unlisted_object = create(:activity_pub_object, :unlisted)

      public_objects = described_class.public_posts
      expect(public_objects).to include(public_object)
      expect(public_objects).not_to include(unlisted_object)
    end

    it '.notes returns only Note objects' do
      note_objects = described_class.notes
      expect(note_objects).to include(note, local_object)
      expect(note_objects).not_to include(article)
    end
  end

  describe 'visibility methods' do
    it '#public? returns true for public objects' do
      object = build(:activity_pub_object, visibility: 'public')
      expect(object.public?).to be true
    end

    it '#unlisted? returns true for unlisted objects' do
      object = build(:activity_pub_object, :unlisted)
      expect(object.unlisted?).to be true
    end

    it '#private? returns true for private objects' do
      object = build(:activity_pub_object, :private)
      expect(object.private?).to be true
    end

    it '#direct? returns true for direct objects' do
      object = build(:activity_pub_object, :direct)
      expect(object.direct?).to be true
    end
  end

  describe 'content methods' do
    it '#reply? returns true for reply objects' do
      object = build(:activity_pub_object, :reply)
      expect(object.reply?).to be true
    end

    it '#sensitive? returns true for sensitive objects' do
      object = build(:activity_pub_object, :sensitive)
      expect(object.sensitive?).to be true
    end
  end

  describe '#public_url' do
    context 'when object is local' do
      let(:actor) { create(:actor, username: 'testuser') }
      let(:object) { create(:activity_pub_object, actor: actor, local: true) }

      it 'returns API-style URL (client compatibility)' do
        expected = "#{Rails.application.config.activitypub.base_url}/users/testuser/posts/#{object.id}"
        expect(object.public_url).to eq(expected)
      end
    end

    context 'when object is remote' do
      let(:object) { create(:activity_pub_object, :remote, ap_id: 'https://example.com/posts/123') }

      it 'returns ap_id for remote objects' do
        expect(object.public_url).to eq('https://example.com/posts/123')
      end
    end
  end

  describe '#to_activitypub' do
    let(:object) { create(:activity_pub_object) }
    let(:activitypub_json) { object.to_activitypub }

    it 'includes required ActivityPub fields' do
      expect(activitypub_json).to include(
        '@context',
        'id',
        'type',
        'attributedTo',
        'content',
        'published',
        'to',
        'cc'
      )
    end

    it 'has correct type' do
      expect(activitypub_json['type']).to eq('Note')
    end

    it 'includes actor attribution' do
      expect(activitypub_json['attributedTo']).to eq(object.actor.ap_id)
    end

    context 'with poll' do
      let(:poll) { create(:poll, object: object, options: [{ 'title' => 'Option 1' }, { 'title' => 'Option 2' }]) }

      before { poll }

      it 'changes type to Question' do
        expect(activitypub_json['type']).to eq('Question')
      end

      it 'includes poll options' do
        expect(activitypub_json).to have_key('oneOf')
        expect(activitypub_json['oneOf']).to be_an(Array)
      end
    end
  end

  describe 'callbacks' do
    describe 'before_save callbacks' do
      let(:object) { build(:activity_pub_object, content: '<p>Hello <strong>world</strong></p>') }

      it 'extracts plaintext from HTML content' do
        object.save!
        expect(object.content_plaintext).to eq('Hello world')
      end
    end

    describe 'after_create callbacks' do
      let(:actor) { create(:actor) }

      it 'updates actor posts count for local Note objects' do
        expect do
          create(:activity_pub_object, actor: actor, object_type: 'Note', local: true)
        end.to change { actor.reload.posts_count }.by(1)
      end

      it 'creates activity for local objects' do
        expect do
          create(:activity_pub_object, actor: actor, local: true)
        end.to change(Activity, :count).by(1)
      end
    end
  end

  describe '#perform_edit!' do
    let(:object) { create(:activity_pub_object, content: 'Original content') }

    it 'creates edit snapshot before updating' do
      expect do
        object.perform_edit!(content: 'Updated content')
      end.to change(StatusEdit, :count).by(1)
    end

    it 'updates content and sets edited_at' do
      object.perform_edit!(content: 'Updated content')

      # after_updateでprocess_text_contentが実行され<p>タグで囲まれる
      expect(object.reload.content).to eq('<p>Updated content</p>')
      expect(object.edited_at).to be_present
    end

    it 'returns true on successful edit' do
      result = object.perform_edit!(content: 'Updated content')
      expect(result).to be true
    end
  end

  describe 'content processing' do
    let(:object) { create(:activity_pub_object) }

    describe '#process_text_content' do
      it 'successfully calls ActivityPubContentProcessor to process text content' do
        expect do
          object.send(:process_text_content)
        end.not_to raise_error
      end
    end

    describe '#public_url' do
      it 'successfully calls ActivityPubContentProcessor to get public URL' do
        expect do
          object.public_url
        end.not_to raise_error
      end
    end
  end

  describe 'type checking methods' do
    describe '#reply?' do
      it 'returns true when in_reply_to_ap_id is present' do
        object = build(:activity_pub_object, in_reply_to_ap_id: 'https://example.com/post/123')
        expect(object.reply?).to be true
      end

      it 'returns false when in_reply_to_ap_id is nil' do
        object = build(:activity_pub_object, in_reply_to_ap_id: nil)
        expect(object.reply?).to be false
      end
    end

    describe '#edited?' do
      it 'returns true when edited_at is present' do
        object = build(:activity_pub_object, edited_at: Time.current)
        expect(object.edited?).to be true
      end

      it 'returns false when edited_at is nil' do
        object = build(:activity_pub_object, edited_at: nil)
        expect(object.edited?).to be false
      end
    end
  end

  describe 'counting methods' do
    let(:object) { create(:activity_pub_object) }

    describe '#quoted?' do
      it 'returns true when object has quote posts' do
        object = create(:activity_pub_object)
        quoted_object = create(:activity_pub_object)

        # このオブジェクトが他のオブジェクトを引用するQuotePostを作成
        create(:quote_post, object: object, quoted_object: quoted_object)

        expect(object.quoted?).to be true
      end

      it 'returns false when object has no quote posts' do
        object = create(:activity_pub_object)
        expect(object.quoted?).to be false
      end
    end
  end

  describe 'activity creation callbacks' do
    let(:object) { build(:activity_pub_object, local: true, visibility: 'public') }

    describe 'after_create callback' do
      it 'creates activity when needed' do
        # コールバックは実際のオブジェクト作成後に2回呼ばれることがある（条件によって）
        # 重要なのは実際にActivityが作成されること
        expect do
          create(:activity_pub_object, local: true, visibility: 'public')
        end.to change(Activity, :count).by(1)
      end
    end

    describe 'after_update callback' do
      it 'updates content successfully' do
        note_object = create(:activity_pub_object, object_type: 'Note', local: true, content: 'Original content')

        # after_createでprocess_text_contentが実行され<p>タグで囲まれる
        expect do
          note_object.update!(content: 'Updated note content')
        end.to change { note_object.reload.content }.from('<p>Original content</p>').to('<p>Updated note content</p>')
      end

      it 'updates visibility successfully' do
        note_object = create(:activity_pub_object, object_type: 'Note', local: true, visibility: 'public')

        expect do
          note_object.update!(visibility: 'private')
        end.to change { note_object.reload.visibility }.from('public').to('private')
      end
    end
  end

  describe 'sensitive content handling' do
    describe '#sensitive?' do
      it 'returns true when sensitive is true' do
        object = build(:activity_pub_object, sensitive: true)
        expect(object.sensitive?).to be true
      end

      it 'returns false when sensitive is false' do
        object = build(:activity_pub_object, sensitive: false)
        expect(object.sensitive?).to be false
      end

      it 'defaults to false when sensitive is nil' do
        object = build(:activity_pub_object, sensitive: nil)
        object.valid?
        expect(object.sensitive?).to be false
      end
    end
  end

  describe 'url and identification methods' do
    describe '#local?' do
      it 'returns true for local objects' do
        object = create(:activity_pub_object, local: true)

        expect(object.local?).to be true
      end

      it 'returns false for remote objects' do
        remote_actor = create(:actor, :remote)
        object = create(:activity_pub_object, local: false, actor: remote_actor, ap_id: 'https://remote.example.com/objects/123')

        expect(object.local?).to be false
      end
    end
  end

  describe 'ActivityPub ID generation' do
    describe '#generate_ap_id' do
      it 'generates ActivityPub ID for local objects' do
        local_actor = create(:actor, local: true, username: 'testuser')
        object = build(:activity_pub_object, actor: local_actor, local: true, id: 123)

        ap_id = object.send(:generate_ap_id)

        expect(ap_id).to include(local_actor.username)
        expect(ap_id).to include('123')
        expect(ap_id).to match(/^https?:\/\//)
      end

      it 'includes object ID in the generated URL' do
        local_actor = create(:actor, local: true, username: 'testuser')
        object = build(:activity_pub_object, actor: local_actor, local: true, id: 456)

        ap_id = object.send(:generate_ap_id)

        expect(ap_id).to include('456')
      end
    end

    describe '#base_url' do
      it 'returns configured base URL' do
        object = create(:activity_pub_object)

        base_url = object.send(:base_url)

        expect(base_url).to be_a(String)
        expect(base_url).to match(/^https?:\/\//)
      end
    end
  end

  describe 'conversation and threading' do
    describe '#set_conversation_id' do
      it 'sets conversation ID for reply objects' do
        parent_object = create(:activity_pub_object, conversation_ap_id: 'conv123')
        reply_object = build(:activity_pub_object, in_reply_to_ap_id: parent_object.ap_id)

        allow(described_class).to receive(:find_by).with(ap_id: parent_object.ap_id).and_return(parent_object)

        reply_object.send(:set_conversation_id)

        expect(reply_object.conversation_ap_id).to eq('conv123')
      end

      it 'generates new conversation ID for non-reply objects' do
        object = build(:activity_pub_object, in_reply_to_ap_id: nil, local: true, ap_id: 'https://example.com/objects/123')

        object.send(:set_conversation_id)

        expect(object.conversation_ap_id).to be_present
        expect(object.conversation_ap_id).to eq(object.ap_id)
      end
    end
  end

  describe 'activity creation methods' do
    describe '#create_update_activity' do
      it 'creates an Update activity for local objects' do
        object = create(:activity_pub_object, local: true, object_type: 'Note')

        expect do
          object.send(:create_update_activity)
        end.to change(Activity, :count).by(1)

        activity = Activity.last
        expect(activity.activity_type).to eq('Update')
        expect(activity.actor_id).to eq(object.actor.id)
      end
    end

    describe 'delivery of a new post' do
      include ActiveJob::TestHelper

      let(:author) { create(:actor, local: true) }
      let(:follower) { create(:actor, :remote) }

      before { create(:follow, :accepted, actor: follower, target_actor: author) }

      def queued_deliveries
        enqueued_jobs.select { |job| job[:job] == SendActivityJob }.map { |job| [Activity.find(job[:args].first), job[:args].second] }
      end

      it 'queues the Create of a post of this server for the inboxes of its followers' do
        status = create(:activity_pub_object, actor: author)

        activity, inboxes = queued_deliveries.sole
        expect(activity).to have_attributes(activity_type: 'Create', object_ap_id: status.ap_id, actor: author)
        expect(inboxes).to eq([follower.inbox_url])
      end

      it 'queues nothing for a post taken in from another server' do
        create(:activity_pub_object, :remote, actor: follower)

        expect(queued_deliveries).to be_empty
      end
    end
  end

  describe 'delivery to relays' do
    include ActiveJob::TestHelper

    let(:author) { create(:actor) }
    let!(:relay) { create(:relay, :accepted) }

    before { create(:relay, :pending) }

    # 投稿の活動(Create/Update)の配送先
    def delivery_inboxes(status)
      inboxes = []
      allow(status).to receive(:enqueue_send_activity) { |_activity, urls| inboxes.concat(urls) }
      status.send(:queue_activity_delivery, Activity.find_by!(object_ap_id: status.ap_id, activity_type: 'Create'))
      inboxes
    end

    it 'sends the activities of a public post to the subscribed relays only' do
      status = create(:activity_pub_object, actor: author, visibility: 'public')

      expect(delivery_inboxes(status)).to eq([relay.inbox_url])
    end

    it 'does not send unlisted or followers-only posts to the relays' do
      %w[unlisted private].each do |visibility|
        status = create(:activity_pub_object, actor: author, visibility: visibility)

        expect(delivery_inboxes(status)).to be_empty
      end
    end

    it 'sends the Delete of a public reply to the relays, as its Create was sent there' do
      status = create(:activity_pub_object, actor: author, visibility: 'public',
                                            in_reply_to_ap_id: 'https://remote.example.com/notes/1')
      clear_enqueued_jobs

      status.destroy!

      delete_jobs = enqueued_jobs.select { |job| job['job_class'] == 'SendActivityJob' }
      expect(delete_jobs.flat_map { |job| job['arguments'].last }).to eq([relay.inbox_url])
    end
  end

  describe 'default value setters' do
    describe '#set_local_flag' do
      it 'sets local flag based on actor' do
        local_actor = create(:actor, local: true)
        object = build(:activity_pub_object, actor: local_actor, local: nil)

        object.send(:set_local_flag)

        expect(object.local).to be true
      end

      it 'sets remote flag for remote actors' do
        remote_actor = create(:actor, :remote)
        object = build(:activity_pub_object, actor: remote_actor, local: nil)

        object.send(:set_local_flag)

        expect(object.local).to be false
      end
    end

    describe '#set_visibility_and_language' do
      it 'sets default visibility to public' do
        object = build(:activity_pub_object, visibility: nil)

        object.send(:set_visibility_and_language)

        expect(object.visibility).to eq('public')
      end

      it 'sets default language to Japanese' do
        object = build(:activity_pub_object, language: nil)

        object.send(:set_visibility_and_language)

        expect(object.language).to eq('ja')
      end

      it 'preserves existing visibility' do
        object = build(:activity_pub_object, visibility: 'private')

        object.send(:set_visibility_and_language)

        expect(object.visibility).to eq('private')
      end
    end

    describe '#set_sensitivity' do
      it 'sets default sensitivity to false' do
        object = build(:activity_pub_object, sensitive: nil)

        object.send(:set_sensitivity)

        expect(object.sensitive).to be false
      end

      it 'preserves existing sensitivity value' do
        object = build(:activity_pub_object, sensitive: true)

        object.send(:set_sensitivity)

        expect(object.sensitive).to be true
      end
    end
  end
end
