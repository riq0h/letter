# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPubObject, type: :model do
  describe 'associations' do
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

    it '.notes returns only Note objects' do
      note_objects = described_class.notes
      expect(note_objects).to include(note, local_object)
      expect(note_objects).not_to include(article)
    end
  end

  describe 'visibility methods' do
    it '#direct? is true only for direct objects' do
      expect(build(:activity_pub_object, :direct).direct?).to be true
      expect(build(:activity_pub_object, :private).direct?).to be false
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
    describe 'after_update callback' do
      it 'updates content successfully' do
        note_object = create(:activity_pub_object, object_type: 'Note', local: true, content: 'Original content')

        # after_createでprocess_text_contentが実行され<p>タグで囲まれる
        expect do
          note_object.update!(content: 'Updated note content')
        end.to change { note_object.reload.content }.from('<p>Original content</p>').to('<p>Updated note content</p>')
      end
    end
  end

  describe 'sensitive content handling' do
    describe '#sensitive?' do
      it 'defaults to false when sensitive is nil' do
        object = build(:activity_pub_object, sensitive: nil)
        object.valid?
        expect(object.sensitive?).to be false
      end
    end
  end

  describe 'ActivityPub ID generation' do
    it 'gives a post of this server an id under the posts of its author' do
      local_actor = create(:actor, local: true, username: 'testuser')

      object = described_class.create!(actor: local_actor, object_type: 'Note', content: 'Hello', local: true)

      expect(object.ap_id).to eq("#{Rails.application.config.activitypub.base_url}/users/testuser/posts/#{object.id}")
    end
  end

  describe 'conversation and threading' do
    it 'puts a reply into the conversation of its parent' do
      parent_object = create(:activity_pub_object, conversation_ap_id: 'conv123')

      reply_object = create(:activity_pub_object, in_reply_to_ap_id: parent_object.ap_id)

      expect(reply_object.conversation_ap_id).to eq('conv123')
    end

    it 'starts a conversation of its own for a post that is not a reply' do
      object = create(:activity_pub_object, in_reply_to_ap_id: nil)

      expect(object.conversation_ap_id).to eq(object.ap_id)
    end
  end

  describe 'activity creation methods' do
    describe 'delivery of a post' do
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

      it 'records an Update and queues it for the followers when the post is distributed again' do
        status = create(:activity_pub_object, actor: author)
        clear_enqueued_jobs

        expect { status.redistribute! }.to change(Activity.where(activity_type: 'Update'), :count).by(1)

        activity, inboxes = queued_deliveries.sole
        expect(activity).to have_attributes(activity_type: 'Update', object_ap_id: status.ap_id, actor: author)
        expect(inboxes).to eq([follower.inbox_url])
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

  describe 'default values' do
    it 'takes the local flag from the actor when it is not given' do
      own = build(:activity_pub_object, actor: create(:actor, local: true), local: nil)
      taken_in = build(:activity_pub_object, actor: create(:actor, :remote), local: nil)

      own.valid?
      taken_in.valid?

      expect(own.local).to be true
      expect(taken_in.local).to be false
    end

    it 'fills in public visibility and the Japanese language when they are not given' do
      object = build(:activity_pub_object, visibility: nil, language: nil)

      object.valid?

      expect(object).to have_attributes(visibility: 'public', language: 'ja')
    end

    it 'keeps the visibility and the sensitivity that were given' do
      object = build(:activity_pub_object, visibility: 'private', sensitive: true)

      object.valid?

      expect(object).to have_attributes(visibility: 'private', sensitive: true)
    end
  end
end
