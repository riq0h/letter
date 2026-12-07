# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActorSerializer do
  let(:actor) { create(:actor, local: true, discoverable: true) }
  let(:serializer) { described_class.new(actor) }

  describe '#to_activitypub' do
    subject(:result) { serializer.to_activitypub }

    # 全文検索に載せてよいかは、見つけやすさ(discoverable)とは別の設定で、既定は載せない(Mastodonと同じ)
    it 'does not allow full-text search by default, even when the account is discoverable' do
      expect(result).to have_key('indexable')
      expect(result['indexable']).to be(false)
    end

    it 'follows its own setting, apart from discoverable' do
      actor.update!(indexable: true, discoverable: false)

      expect(result['indexable']).to be(true)
      expect(result['discoverable']).to be(false)
    end

    it 'includes alsoKnownAs as empty array' do
      expect(result).to have_key('alsoKnownAs')
      expect(result['alsoKnownAs']).to eq([])
    end

    it 'includes toot namespace in @context' do
      context = result['@context']
      context_objects = context.select { |c| c.is_a?(Hash) }
      toot_ns = context_objects.find { |c| c.key?('toot') }

      expect(toot_ns).to be_present
      expect(toot_ns['toot']).to eq('http://joinmastodon.org/ns#')
    end

    it 'includes indexable in @context namespace' do
      context = result['@context']
      context_objects = context.select { |c| c.is_a?(Hash) }
      indexable_ns = context_objects.find { |c| c.key?('indexable') }

      expect(indexable_ns).to be_present
      expect(indexable_ns['indexable']).to eq('toot:indexable')
    end

    it 'includes focalPoint definition in @context' do
      context = result['@context']
      context_objects = context.select { |c| c.is_a?(Hash) }
      fp_ns = context_objects.find { |c| c.key?('focalPoint') }

      expect(fp_ns).to be_present
    end

    # アバター・ヘッダーの説明(代替テキスト)は、画像の summary に出す(MastodonのActivityPub::ImageSerializerと同じ)
    describe 'descriptions of the avatar and the header' do
      def attach_images
        image = Rails.root.join('spec/fixtures/files/test_image.png')
        actor.attach_avatar_with_folder(io: image.open('rb'), filename: 'face.png', content_type: 'image/png')
        ActorImageProcessor.new(actor).attach_header_with_folder(io: image.open('rb'), filename: 'sky.png',
                                                                 content_type: 'image/png')
      end

      it 'puts each description in the summary of its image' do
        attach_images
        actor.update!(avatar_description: 'A cup of tea', header_description: 'A tea field')

        expect(result['icon']).to include('type' => 'Image', 'mediaType' => 'image/png', 'summary' => 'A cup of tea')
        expect(result['image']).to include('type' => 'Image', 'summary' => 'A tea field')
      end

      it 'leaves the summary out when there is no description' do
        attach_images

        expect(result['icon']).not_to have_key('summary')
        expect(result['image']).not_to have_key('summary')
      end

      it 'does not describe the default icon with the description of a removed avatar' do
        actor.update!(avatar_description: 'A cup of tea')

        expect(result['icon']).not_to have_key('summary')
      end
    end

    it 'includes verified_at in attachment when present' do
      actor.update!(fields: [
        { name: 'Website', value: 'https://example.com', verified_at: '2024-01-01T00:00:00Z' }
      ].to_json)

      attachments = result['attachment']
      expect(attachments).to be_present
      expect(attachments.first['verified_at']).to eq('2024-01-01T00:00:00Z')
    end

    it 'omits verified_at in attachment when not present' do
      actor.update!(fields: [
        { name: 'Website', value: 'https://example.com' }
      ].to_json)

      attachments = result['attachment']
      expect(attachments).to be_present
      expect(attachments.first).not_to have_key('verified_at')
    end

    it 'defines the terms Mastodon uses for the actor in @context' do
      definitions = result['@context'].grep(Hash).reduce({}, :merge)

      expect(definitions).to include(
        'manuallyApprovesFollowers' => 'as:manuallyApprovesFollowers',
        'featured' => { '@id' => 'toot:featured', '@type' => '@id' }
      )
    end

    # cid/v1 は @protected なので、後ろの辞書でその語を定義し直すと、JSON-LDの処理系が文書を拒む
    it 'does not redefine the protected terms of the Controlled Identifiers context placed before it' do
      cid_protected_terms = %w[
        id type alsoKnownAs assertionMethod authentication capabilityDelegation capabilityInvocation
        controller keyAgreement service verificationMethod JsonWebKey Multikey
      ]
      context = result['@context']
      later_definitions = context[(context.index('https://www.w3.org/ns/cid/v1') + 1)..].grep(Hash).reduce({}, :merge)

      expect(later_definitions.keys & cid_protected_terms).to eq([])
    end
  end

  # Mastodonは、値がリンク1つだけで、その文字列全体がhrefと一致するときにだけ、rel="me"で認証する
  describe 'profile links' do
    def link_in(url)
      actor.update!(fields: [{ name: 'Site', value: url }].to_json)
      fragment = Nokogiri::HTML5.fragment(serializer.to_activitypub['attachment'].first['value'])
      expect(fragment.children.size).to eq(1)
      fragment.children.first
    end

    it 'makes the whole text of the link the same as its href' do
      link = link_in('https://www.site.example/about?a=1&b=2')

      expect(link.name).to eq('a')
      expect(link['href']).to eq('https://www.site.example/about?a=1&b=2')
      expect(link.text).to eq(link['href'])
      expect(link['rel'].split).to include('me')
    end

    it 'hides the scheme and the end of a long address' do
      link = link_in('https://site.example/a/very/long/path/that/goes/on/and/on')

      expect(link.text).to eq('https://site.example/a/very/long/path/that/goes/on/and/on')
      expect(link.css('span.invisible').map(&:text)).to eq(['https://', 'that/goes/on/and/on'])
      expect(link.at_css('span.ellipsis').text).to eq('site.example/a/very/long/path/')
    end

    it 'leaves a value that is not an address as it is' do
      actor.update!(fields: [{ name: 'Place', value: 'Tokyo' }].to_json)

      expect(serializer.to_activitypub['attachment'].first['value']).to eq('Tokyo')
    end

    it 'does not turn an address followed by other words into one link' do
      actor.update!(fields: [{ name: 'Site', value: 'https://site.example and more' }].to_json)

      expect(serializer.to_activitypub['attachment'].first['value']).to eq('https://site.example and more')
    end

    it 'shows the last character instead of cutting it off when only one would be hidden' do
      link = link_in("https://site.example/#{'a' * 18}")

      expect(link.css('span.invisible').map(&:text)).to eq(['https://', ''])
      expect(link.at_css('span.ellipsis')).to be_nil
    end
  end

  describe 'custom emojis in the profile' do
    before do
      emoji = build(:custom_emoji, shortcode: 'wave')
      emoji.image.attach(io: StringIO.new('GIF89a'), filename: 'wave.gif', content_type: 'image/gif')
      emoji.save!
      actor.update!(display_name: 'Rin :wave:')
    end

    it 'uses an IRI as the id of the Emoji, the same one GET /emojis/:shortcode answers to' do
      tag = serializer.to_activitypub['tag'].find { |t| t['type'] == 'Emoji' }

      expect(tag['id']).to eq("#{Rails.application.config.activitypub.base_url}/emojis/wave")
      expect(tag['icon']['mediaType']).to eq('image/gif')
    end

    it 'leaves out the media type of an emoji whose image is not stored here' do
      create(:custom_emoji, :remote, shortcode: 'faraway', image_url: 'https://far.example/emoji/faraway.png')
      actor.update!(display_name: 'Rin :faraway:')

      tag = serializer.to_activitypub['tag'].find { |t| t['name'] == ':faraway:' }

      expect(tag['icon']).not_to have_key('mediaType')
      expect(tag['icon']['url']).to eq('https://far.example/emoji/faraway.png')
    end
  end
end
