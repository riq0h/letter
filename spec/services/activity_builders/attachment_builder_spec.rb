# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityBuilders::AttachmentBuilder do
  let(:actor) { create(:actor, local: true) }
  let(:status) { create(:activity_pub_object, :note, actor: actor) }

  describe '#build' do
    it 'includes focalPoint when metadata has focus coordinates' do
      create(:media_attachment,
             actor: actor,
             object: status,
             metadata: { focus_x: 0.5, focus_y: -0.25 }.to_json)

      result = described_class.new(status).build

      expect(result.first).to have_key('focalPoint')
      expect(result.first['focalPoint']).to eq([0.5, -0.25])
    end

    it 'omits focalPoint when metadata has no focus data' do
      create(:media_attachment,
             actor: actor,
             object: status,
             metadata: { width: 640, height: 480 }.to_json)

      result = described_class.new(status).build

      expect(result.first).not_to have_key('focalPoint')
    end

    it 'omits focalPoint when metadata is nil' do
      create(:media_attachment,
             actor: actor,
             object: status,
             metadata: nil)

      result = described_class.new(status).build

      expect(result.first).not_to have_key('focalPoint')
    end

    it 'sends the description as the alt text' do
      create(:media_attachment, actor: actor, object: status, description: 'A cat on a sofa',
                                file_name: 'IMG_20261201_083015.jpg')

      expect(described_class.new(status).build.first['name']).to eq('A cat on a sofa')
    end

    it 'sends no alt text, rather than the file name, when there is no description' do
      [nil, ''].each do |description|
        status.media_attachments.destroy_all
        create(:media_attachment, actor: actor, object: status, description: description,
                                  file_name: 'IMG_20261201_083015.jpg')

        expect(described_class.new(status.reload).build.first).not_to have_key('name')
      end
    end
  end
end
