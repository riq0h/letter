# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Activity, type: :model do
  describe 'associations' do
    it { is_expected.to belong_to(:actor) }
    it { is_expected.to belong_to(:object).optional }
  end

  describe 'validations' do
    let(:activity) { build(:activity) }

    it { is_expected.to validate_presence_of(:ap_id) }

    it 'validates uniqueness of ap_id' do
      existing_activity = create(:activity)
      duplicate_activity = build(:activity, ap_id: existing_activity.ap_id)
      expect(duplicate_activity).not_to be_valid
      expect(duplicate_activity.errors[:ap_id]).to include('has already been taken')
    end

    it { is_expected.to validate_presence_of(:activity_type) }
    it { is_expected.to validate_inclusion_of(:activity_type).in_array(Activity::ACTIVITY_TYPES) }

    it 'validates activity_type inclusion' do
      activity.activity_type = 'InvalidType'
      expect(activity).not_to be_valid
      expect(activity.errors[:activity_type]).to include('is not included in the list')
    end

    it 'validates published_at presence through callback' do
      activity = build(:activity, published_at: nil)
      activity.valid?
      expect(activity.published_at).to be_present
    end
  end

  describe 'scopes' do
    let!(:local_activity) { create(:activity, local: true) }
    let!(:remote_activity) { create(:activity, :remote) }
    let!(:follow_activity) { create(:activity, :follow) }
    let!(:like_activity) { create(:activity, :like) }

    it '.local returns only local activities' do
      expect(described_class.local).to include(local_activity)
      expect(described_class.local).not_to include(remote_activity)
    end

    it '.remote returns only remote activities' do
      expect(described_class.remote).to include(remote_activity)
      expect(described_class.remote).not_to include(local_activity)
    end

    it '.delivered returns only delivered activities' do
      delivered_activity = create(:activity, delivered_at: Time.current)
      undelivered_activity = create(:activity, delivered_at: nil)

      expect(described_class.delivered).to include(delivered_activity)
      expect(described_class.delivered).not_to include(undelivered_activity)
    end

    it '.undelivered returns only undelivered activities' do
      delivered_activity = create(:activity, delivered_at: Time.current)
      undelivered_activity = create(:activity, delivered_at: nil)

      expect(described_class.undelivered).to include(undelivered_activity)
      expect(described_class.undelivered).not_to include(delivered_activity)
    end

    it '.recent orders by published_at desc' do
      # Clear existing activities to avoid test pollution
      described_class.delete_all

      create(:activity, published_at: 1.hour.ago)
      create(:activity, published_at: Time.current)

      recent_activities = described_class.recent.limit(2)
      expect(recent_activities.first.published_at).to be > recent_activities.second.published_at
    end

    it '.by_type returns activities of specific type' do
      expect(described_class.by_type('Follow')).to include(follow_activity)
      expect(described_class.by_type('Follow')).not_to include(like_activity)
    end

    it '.follows returns only Follow activities' do
      expect(described_class.follows).to include(follow_activity)
      expect(described_class.follows).not_to include(like_activity)
    end

    it '.likes returns only Like activities' do
      expect(described_class.likes).to include(like_activity)
      expect(described_class.likes).not_to include(follow_activity)
    end
  end

  describe '#local?' do
    it 'returns true for local activities' do
      activity = build(:activity, local: true)
      expect(activity.local?).to be true
    end

    it 'returns false for remote activities' do
      activity = build(:activity, :remote)
      expect(activity.local?).to be false
    end
  end

  describe '#target_object' do
    context 'when object is present' do
      let(:object) { create(:activity_pub_object) }
      let(:activity) { create(:activity, object_ap_id: object.ap_id) }

      it 'returns the associated object' do
        expect(activity.target_object).to eq(object)
      end
    end

    context 'when object is not present but target_ap_id exists' do
      let(:target_actor) { create(:actor, :remote) }
      let(:activity) { create(:activity, :follow, target_ap_id: target_actor.ap_id, object_ap_id: nil) }

      it 'finds target by ap_id' do
        expect(activity.target_object).to eq(target_actor)
      end
    end

    context 'when neither object nor target_ap_id is present' do
      let(:activity) { build(:activity, object_ap_id: nil, target_ap_id: nil) }

      it 'returns nil' do
        expect(activity.target_object).to be_nil
      end
    end
  end

  describe 'type checking methods' do
    describe '#create?' do
      it 'returns true for Create activities' do
        activity = build(:activity, activity_type: 'Create')
        expect(activity.create?).to be true
      end

      it 'returns false for non-Create activities' do
        activity = build(:activity, :follow)
        expect(activity.create?).to be false
      end
    end

    describe '#follow?' do
      it 'returns true for Follow activities' do
        activity = build(:activity, :follow)
        expect(activity.follow?).to be true
      end

      it 'returns false for non-Follow activities' do
        activity = build(:activity, activity_type: 'Create')
        expect(activity.follow?).to be false
      end
    end

    describe '#accept?' do
      it 'returns true for Accept activities' do
        activity = build(:activity, activity_type: 'Accept')
        expect(activity.accept?).to be true
      end

      it 'returns false for non-Accept activities' do
        activity = build(:activity, activity_type: 'Create')
        expect(activity.accept?).to be false
      end
    end

    describe '#like?' do
      it 'returns true for Like activities' do
        activity = build(:activity, :like)
        expect(activity.like?).to be true
      end

      it 'returns false for non-Like activities' do
        activity = build(:activity, activity_type: 'Create')
        expect(activity.like?).to be false
      end
    end

    describe '#announce?' do
      it 'returns true for Announce activities' do
        activity = build(:activity, :announce)
        expect(activity.announce?).to be true
      end

      it 'returns false for non-Announce activities' do
        activity = build(:activity, activity_type: 'Create')
        expect(activity.announce?).to be false
      end
    end

    describe '#delete?' do
      it 'returns true for Delete activities' do
        activity = build(:activity, activity_type: 'Delete')
        expect(activity.delete?).to be true
      end

      it 'returns false for non-Delete activities' do
        activity = build(:activity, activity_type: 'Create')
        expect(activity.delete?).to be false
      end
    end

    describe '#undo?' do
      it 'returns true for Undo activities' do
        activity = build(:activity, activity_type: 'Undo')
        expect(activity.undo?).to be true
      end

      it 'returns false for non-Undo activities' do
        activity = build(:activity, activity_type: 'Create')
        expect(activity.undo?).to be false
      end
    end
  end

  describe 'callbacks' do
    describe 'before_validation on create' do
      let(:actor) { create(:actor) }
      let(:activity) { build(:activity, actor: actor, published_at: nil, local: nil, processed: nil) }

      it 'sets published_at when nil' do
        activity.valid?
        expect(activity.published_at).to be_present
      end

      it 'sets local based on actor when nil' do
        activity.valid?
        expect(activity.local).to eq(actor.local?)
      end

      it 'sets processed to false when nil' do
        activity.valid?
        expect(activity.processed).to be false
      end

      it 'generates snowflake ID' do
        expect(activity.id).to be_blank
        activity.valid?
        expect(activity.id).to be_present
      end
    end
  end

  describe 'private methods' do
    let(:activity) { build(:activity) }

    describe '#find_target_by_ap_id' do
      let(:target_object) { create(:activity_pub_object) }
      let(:target_actor) { create(:actor, :remote) }
      let(:target_activity) { create(:activity) }

      it 'finds ActivityPubObject by ap_id' do
        activity.target_ap_id = target_object.ap_id
        expect(activity.send(:find_target_by_ap_id)).to eq(target_object)
      end

      it 'finds Actor by ap_id when object not found' do
        activity.target_ap_id = target_actor.ap_id
        expect(activity.send(:find_target_by_ap_id)).to eq(target_actor)
      end

      it 'finds Activity by ap_id when others not found' do
        activity.target_ap_id = target_activity.ap_id
        expect(activity.send(:find_target_by_ap_id)).to eq(target_activity)
      end

      it 'returns nil when no target found' do
        activity.target_ap_id = 'https://nonexistent.example.com/unknown'
        expect(activity.send(:find_target_by_ap_id)).to be_nil
      end
    end
  end
end
