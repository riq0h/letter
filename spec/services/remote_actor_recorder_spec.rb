# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントの文書からの登録・更新は、どの経路でも同じ項目を同じ規則で保存する
RSpec.describe RemoteActorRecorder do
  include ActiveJob::TestHelper

  let(:uri) { 'https://origin.example/users/dana' }
  let(:pem) { OpenSSL::PKey::RSA.new(2048).public_key.to_pem }
  let(:document) do
    { 'id' => uri, 'type' => 'Service', 'preferredUsername' => 'dana', 'name' => 'Dana &amp; co',
      'summary' => '<p>hello</p>', 'inbox' => "#{uri}/inbox", 'outbox' => "#{uri}/outbox",
      'followers' => "#{uri}/followers", 'following' => "#{uri}/following",
      'featured' => { 'id' => "#{uri}/collections/featured", 'type' => 'OrderedCollection' },
      'endpoints' => { 'sharedInbox' => 'https://origin.example/inbox' },
      'manuallyApprovesFollowers' => true, 'discoverable' => true,
      'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri, 'publicKeyPem' => pem },
      'attachment' => [{ 'type' => 'PropertyValue', 'name' => 'Site', 'value' => 'origin.example' }],
      'tag' => [{ 'type' => 'Emoji', 'name' => ':wave:', 'icon' => { 'type' => 'Image', 'url' => 'https://origin.example/emoji/wave.png' } }] }
  end

  def signature_verifier
    HttpSignatureVerifier.new(method: 'POST', path: '/inbox', headers: {}, body: '')
  end

  describe '.create!' do
    it 'saves every field of the document' do
      actor = described_class.create!(document)

      expect(actor).to have_attributes(
        ap_id: uri, username: 'dana', domain: 'origin.example', local: false, display_name: 'Dana & co',
        note: '<p>hello</p>', actor_type: 'Service', inbox_url: "#{uri}/inbox", outbox_url: "#{uri}/outbox",
        followers_url: "#{uri}/followers", following_url: "#{uri}/following",
        featured_url: "#{uri}/collections/featured", shared_inbox_url: 'https://origin.example/inbox',
        public_key: pem, manually_approves_followers: true, discoverable: true
      )
      expect(JSON.parse(actor.fields)).to eq([{ 'name' => 'Site', 'value' => 'origin.example' }])
      expect(CustomEmoji.find_by(shortcode: 'wave', domain: 'origin.example')).to be_present
    end

    it 'reads an attachment that is a single object instead of a list' do
      field = { 'type' => 'PropertyValue', 'name' => 'Site', 'value' => 'origin.example' }

      actor = described_class.create!(document.merge('attachment' => field))

      expect(JSON.parse(actor.fields)).to eq([{ 'name' => 'Site', 'value' => 'origin.example' }])
    end

    it 'skips a field whose name or value is not text, and still saves the account' do
      attachment = [{ 'type' => 'PropertyValue', 'name' => 1, 'value' => 'x' },
                    { 'type' => 'PropertyValue', 'name' => 'Pronouns', 'value' => { 'en' => 'they' } },
                    { 'type' => 'PropertyValue', 'name' => 'Site', 'value' => 'origin.example' }]

      actor = described_class.create!(document.merge('attachment' => attachment))

      expect(JSON.parse(actor.fields)).to eq([{ 'name' => 'Site', 'value' => 'origin.example' }])
    end

    it 'saves the same fields whichever way the account is first seen' do
      compared = %w[username domain display_name note actor_type inbox_url outbox_url followers_url following_url
                    featured_url shared_inbox_url public_key fields discoverable manually_approves_followers]
      saved = [
        -> { signature_verifier.send(:create_remote_actor, uri, document) },
        -> { ActorFetcher.new.create_actor_from_data(uri, document) },
        -> { ActorCreationService.create_from_activitypub_data(document) }
      ].map do |register|
        actor = register.call
        attributes = actor.attributes.slice(*compared)
        actor.destroy!
        attributes
      end

      expect(saved.uniq.size).to eq(1)
      expect(saved.first).to include('manually_approves_followers' => true, 'actor_type' => 'Service')
    end

    it 'treats an account that does not say it approves followers as open, and one that does not say it is discoverable as not' do
      actor = signature_verifier.send(:create_remote_actor, uri, document.except('manuallyApprovesFollowers', 'discoverable'))

      expect(actor.manually_approves_followers).to be(false)
      expect(actor.discoverable).to be(false)
    end

    it 'takes in the profile emoji when the signer of a request is registered' do
      signature_verifier.send(:create_remote_actor, uri, document)

      expect(CustomEmoji.find_by(shortcode: 'wave', domain: 'origin.example')).to be_present
    end

    it 'reads a Multikey (assertionMethod) key when there is no publicKeyPem' do
      key = OpenSSL::PKey::RSA.new(2048)
      multikey = { 'id' => "#{uri}#key", 'type' => 'Multikey', 'controller' => uri,
                   'publicKeyMultibase' => MultikeyCodec.encode_rsa(key.public_key) }
      data = document.except('publicKey').merge('assertionMethod' => [multikey])

      actor = ActorFetcher.new.create_actor_from_data(uri, data)

      expect(OpenSSL::PKey.read(actor.public_key).to_der).to eq(key.public_key.to_der)
      expect { ActorFetcher.new.send(:validate_actor_data, data, uri) }.not_to raise_error
    end

    it 'registers an account without an outbox (a relay, for example)' do
      data = document.except('outbox')

      expect { ActorFetcher.new.send(:validate_actor_data, data, uri) }.not_to raise_error
      expect(ActorFetcher.new.create_actor_from_data(uri, data).outbox_url).to eq('')
    end

    it 'does not register a document without an inbox, a key or an account type' do
      [document.except('inbox'), document.except('publicKey'), document.merge('type' => 'Note'),
       document.merge('inbox' => 'javascript:alert(1)')].each do |data|
        expect { described_class.create!(data) }.to raise_error(described_class::Error)
      end
      expect(Actor.where(ap_id: uri)).not_to exist
    end

    it 'queues the avatar and header only when asked to, and the pinned posts when there is a featured collection' do
      expect { described_class.create!(document) }.to have_enqueued_job(UpdatePinPostsJob)
      expect(enqueued_jobs.pluck('job_class')).not_to include('AttachRemoteActorImagesJob')
      Actor.find_by(ap_id: uri).destroy!

      expect { described_class.create!(document, images: true) }.to have_enqueued_job(AttachRemoteActorImagesJob)
    end

    it 'cuts a display name and a note that are too long instead of failing' do
      actor = described_class.create!(document.merge('name' => 'n' * 600, 'summary' => 's' * 10_500))

      expect(actor.display_name.length).to eq(500)
      expect(actor.note.length).to eq(10_000)
    end
  end

  describe '.update!' do
    let(:actor) do
      create(:actor, :remote, ap_id: uri, username: 'dana', domain: 'origin.example', actor_type: 'Person',
                              display_name: 'Old', manually_approves_followers: false,
                              fields: [{ name: 'Old', value: 'field' }].to_json)
    end

    it 'replaces the key, the inboxes and the collections along with the profile' do
      described_class.update!(actor, document)

      expect(actor.reload).to have_attributes(
        display_name: 'Dana & co', actor_type: 'Service', inbox_url: "#{uri}/inbox", outbox_url: "#{uri}/outbox",
        followers_url: "#{uri}/followers", featured_url: "#{uri}/collections/featured",
        shared_inbox_url: 'https://origin.example/inbox', public_key: pem, manually_approves_followers: true
      )
    end

    it 'does not change the identity of the account' do
      described_class.update!(actor, document.merge('preferredUsername' => 'renamed'))

      expect(actor.reload).to have_attributes(ap_id: uri, username: 'dana', domain: 'origin.example')
    end

    it 'clears what the document no longer has' do
      actor.update!(manually_approves_followers: true, featured_url: "#{uri}/collections/featured", note: 'old note')

      described_class.update!(actor, document.except('attachment', 'manuallyApprovesFollowers', 'featured', 'summary'))

      expect(JSON.parse(actor.reload.fields)).to eq([])
      expect(actor.manually_approves_followers).to be(false)
      expect(actor.featured_url).to be_nil
      expect(actor.note).to be_nil
    end

    it 'keeps the key it has when the document carries none' do
      expect { described_class.update!(actor, document.except('publicKey')) }.not_to(change { actor.reload.public_key })
    end

    it 'does not apply a document without an inbox' do
      expect { described_class.update!(actor, document.except('inbox')) }.to raise_error(described_class::Error)
      expect(actor.reload.display_name).to eq('Old')
    end

    it 'queues the avatar and header, and the pinned posts only when the featured collection changed' do
      expect { described_class.update!(actor, document) }
        .to have_enqueued_job(AttachRemoteActorImagesJob).with(actor.id).and(have_enqueued_job(UpdatePinPostsJob))

      expect { described_class.update!(actor, document.merge('name' => 'Again')) }
        .not_to have_enqueued_job(UpdatePinPostsJob)
    end

    it 'leaves a local account alone' do
      local = create(:actor, display_name: 'Owner')

      described_class.update!(local, document.merge('id' => local.ap_id))

      expect(local.reload.display_name).to eq('Owner')
    end
  end

  # 記事の作者として載せてよいサイトのドメイン(attributionDomains)。リンクのカードの作者を確かめるのに使う
  # (MastodonのActivityPub::ProcessAccountServiceと同じく、先に数を切ってから文字列だけを残し、無ければ空にする)
  describe 'the sites the account may be credited on' do
    it 'saves the domains in the form the account settings use, and clears them when the document no longer has them' do
      actor = described_class.create!(document.merge('attributionDomains' => ['https://Blog.Example/', '*.news.example', 7, { 'x' => 1 }]))

      expect(actor.attribution_domains).to eq(%w[blog.example news.example])

      described_class.update!(actor, document.merge('attributionDomains' => 'blog.example'))
      expect(actor.reload.attribution_domains).to eq(['blog.example'])

      described_class.update!(actor, document)
      expect(actor.reload.attribution_domains).to eq([])
    end

    it 'reads up to twice as many domains as Mastodon' do
      domains = Array.new(described_class::MAX_ATTRIBUTION_DOMAINS + 1) { |i| "site#{i}.example" }

      actor = described_class.create!(document.merge('attributionDomains' => domains))

      expect(actor.attribution_domains).to eq(domains.first(512))
    end
  end

  # アバター・ヘッダーの説明(代替テキスト)は、icon・image の summary、無ければ name から読む
  # (MastodonのActivityPub::ProcessAccountService#image_url_and_description と同じ)
  describe 'descriptions of the avatar and the header' do
    def image(**fields)
      { 'type' => 'Image', 'url' => 'https://origin.example/media/picture.png' }.merge(fields.transform_keys(&:to_s))
    end

    it 'saves the summary of the icon and of the image' do
      actor = described_class.create!(document.merge('icon' => image(summary: 'A cup of tea'),
                                                     'image' => image(summary: 'A tea field')))

      expect(actor).to have_attributes(avatar_description: 'A cup of tea', header_description: 'A tea field')
    end

    it 'uses the name when there is no summary' do
      actor = described_class.create!(document.merge('icon' => image(name: ' A cup of tea ', summary: '')))

      expect(actor.avatar_description).to eq('A cup of tea')
    end

    it 'reads a language-tagged text, a list and a language map' do
      actor = described_class.create!(
        document.merge('icon' => [image(summary: [{ '@value' => 'A cup of tea', '@language' => 'en' }])],
                       'image' => image(nameMap: { 'en' => 'A tea field' }))
      )

      expect(actor).to have_attributes(avatar_description: 'A cup of tea', header_description: 'A tea field')
    end

    it 'cuts a description that is too long, and still saves the account' do
      actor = described_class.create!(document.merge('icon' => image(summary: 'a' * 30_000)))

      expect(actor.avatar_description.length).to eq(20_000)
    end

    it 'saves no description for an image without one, or for something that is not text' do
      actor = described_class.create!(document.merge('icon' => image, 'image' => image(summary: { 'en' => 1 }, name: 7)))

      expect(actor).to have_attributes(avatar_description: '', header_description: '')
    end

    it 'follows a later update, and clears the description when it is gone' do
      actor = described_class.create!(document.merge('icon' => image(summary: 'A cup of tea'),
                                                     'image' => image(summary: 'A tea field')))

      described_class.update!(actor, document.merge('icon' => image(summary: 'A pot of tea'), 'image' => image))

      expect(actor.reload).to have_attributes(avatar_description: 'A pot of tea', header_description: '')
    end

    describe '.backfill_image_descriptions' do
      let!(:described) do
        create(:actor, :remote, domain: 'origin.example',
                                raw_data: document.merge('icon' => image(summary: 'A cup of tea')).to_json)
      end
      let!(:plain) { create(:actor, :remote, domain: 'plain.example', raw_data: document.merge('icon' => image).to_json) }
      let!(:broken) { create(:actor, :remote, domain: 'broken.example', raw_data: 'not json') }

      it 'fills in the descriptions found in the stored documents, and counts them' do
        expect(described_class.backfill_image_descriptions).to eq(1)

        expect(described.reload).to have_attributes(avatar_description: 'A cup of tea', header_description: '')
        expect(plain.reload.avatar_description).to eq('')
        expect(broken.reload.avatar_description).to eq('')
      end

      it 'only counts when asked for a dry run' do
        expect(described_class.backfill_image_descriptions(dry_run: true)).to eq(1)

        expect(described.reload.avatar_description).to eq('')
      end
    end
  end
end
