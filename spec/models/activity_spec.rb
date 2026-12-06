# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Activity, type: :model do
  describe 'validations' do
    it { is_expected.to validate_presence_of(:ap_id) }

    it 'validates uniqueness of ap_id' do
      existing_activity = create(:activity)
      duplicate_activity = build(:activity, ap_id: existing_activity.ap_id)
      expect(duplicate_activity).not_to be_valid
      expect(duplicate_activity.errors[:ap_id]).to include('has already been taken')
    end

    it { is_expected.to validate_presence_of(:activity_type) }
    it { is_expected.to validate_inclusion_of(:activity_type).in_array(Activity::ACTIVITY_TYPES) }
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

    context 'when target_ap_id points to a post' do
      let(:status) { create(:activity_pub_object) }
      let(:activity) { build(:activity, object_ap_id: nil, target_ap_id: status.ap_id) }

      it 'finds the post' do
        expect(activity.target_object).to eq(status)
      end
    end

    context 'when target_ap_id points to another activity' do
      let(:target_activity) { create(:activity) }
      let(:activity) { build(:activity, object_ap_id: nil, target_ap_id: target_activity.ap_id) }

      it 'finds the activity' do
        expect(activity.target_object).to eq(target_activity)
      end
    end

    context 'when target_ap_id points to nothing known' do
      let(:activity) { build(:activity, object_ap_id: nil, target_ap_id: 'https://nonexistent.example.com/unknown') }

      it 'returns nil' do
        expect(activity.target_object).to be_nil
      end
    end

    context 'when neither object nor target_ap_id is present' do
      let(:activity) { build(:activity, object_ap_id: nil, target_ap_id: nil) }

      it 'returns nil' do
        expect(activity.target_object).to be_nil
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
end
