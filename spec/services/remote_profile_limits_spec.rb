# frozen_string_literal: true

require 'rails_helper'

# 他サーバのアカウントのプロフィールを受け取るときの上限。
# 補足情報は、PropertyValue の先頭100件だけを読み、名前は4,096字・内容は10,000字で切る(断らない)。
# ユーザ名が4,096字を超えるアカウントは受け取らない
RSpec.describe 'Limits on the profile of a remote account', type: :request do
  let(:uri) { 'https://origin.example/users/dana' }
  let(:document) do
    { 'id' => uri, 'type' => 'Person', 'preferredUsername' => 'dana', 'name' => 'Dana', 'inbox' => "#{uri}/inbox",
      'publicKey' => { 'id' => "#{uri}#main-key", 'owner' => uri,
                       'publicKeyPem' => OpenSSL::PKey::RSA.new(2048).public_key.to_pem } }
  end

  def field(name, value)
    { 'type' => 'PropertyValue', 'name' => name, 'value' => value }
  end

  def saved_fields(*attachment)
    JSON.parse(RemoteActorRecorder.create!(document.merge('attachment' => attachment)).fields)
  end

  def saved_value(value)
    saved_fields(field('Site', value)).first['value']
  end

  describe 'the number of profile fields' do
    it 'reads only the first 100 PropertyValue items, however many are sent' do
      link = { 'type' => 'Link', 'href' => 'https://origin.example/' }
      unreadable = (1..5).map { |n| field(n, 'not a name') }
      readable = (1..3_000).map { |n| field("Field #{n}", "Value #{n}") }

      fields = saved_fields(link, *unreadable, *readable)

      expect(fields.pluck('name')).to eq((1..95).map { |n| "Field #{n}" })
    end
  end

  describe 'the length of a profile field' do
    it 'keeps a name of 4,096 characters and a value of 10,000 characters as they are' do
      html = "<p>#{'a' * 9_993}</p>"

      fields = saved_fields(field('な' * 4_096, 'あ' * 10_000), field('Site', html))

      expect(fields).to eq([{ 'name' => 'な' * 4_096, 'value' => 'あ' * 10_000 }, { 'name' => 'Site', 'value' => html }])
    end

    it 'cuts a longer name and a longer value, and keeps the field and the ones after it' do
      fields = saved_fields(field('な' * 4_097, 'あ' * 12_000), field('Site', 'origin.example'))

      expect(fields).to eq([{ 'name' => 'な' * 4_096, 'value' => 'あ' * 10_000 },
                            { 'name' => 'Site', 'value' => 'origin.example' }])
    end

    it 'does not leave half of a character reference at the cut' do
      expect(saved_value("#{'a' * 9_997}&amp; co")).to eq('a' * 9_997)
    end

    it 'keeps an ampersand at the cut that does not start a character reference' do
      expect(saved_value("#{'a' * 9_997}Q&A more")).to eq("#{'a' * 9_997}Q&A")
    end

    it 'keeps a cut plain-text value as text, even when its references spell tags' do
      text = '&lt;b&gt;x&lt;/b&gt; Tom &amp; Jerry '
      actor = RemoteActorRecorder.create!(document.merge('attachment' => [field('Note', text + ('a' * 10_000))]))

      kept = 'a' * (10_000 - text.length)
      expect(JSON.parse(actor.fields).first['value']).to eq("<b>x</b> Tom & Jerry #{kept}")

      get "/api/v1/accounts/#{actor.id}"

      expect(response.parsed_body['fields'].first['value']).to eq("&lt;b&gt;x&lt;/b&gt; Tom &amp; Jerry #{kept}")
    end

    it 'closes the elements that the cut left open, and stays within the limit' do
      opening = '<p><a href="https://site.example/" rel="me">'
      closing = '</a></p>'

      value = saved_value("#{opening}#{'a' * 12_000}</a> and more</p>")

      expect(value).to eq("#{opening}#{'a' * (10_000 - opening.length - closing.length)}#{closing}")
      expect(value.length).to eq(10_000)
    end

    it 'drops a tag that the cut split' do
      value = saved_value(%(<b>bold</b> #{'a' * 9_978}<a href="https://site.example/a/long/path">site</a>))

      expect(value).to eq("<b>bold</b> #{'a' * 9_978}")
    end

    it 'saves plain text when the cut leaves no tag' do
      value = saved_value(%(Tea &amp; coffee #{'a' * 9_975}<a href="https://site.example/a/long/path">site</a>))

      expect(value).to eq("Tea & coffee #{'a' * 9_975}")
    end

    it 'empties a cut value that carries too many tags to rebuild' do
      fields = saved_fields(field('Tags', '<p>x' * 2_600), field('Site', 'origin.example'))

      expect(fields).to eq([{ 'name' => 'Tags', 'value' => '' }, { 'name' => 'Site', 'value' => 'origin.example' }])
    end

    it 'gives the clients a whole link for a value that was cut' do
      actor = RemoteActorRecorder.create!(
        document.merge('attachment' => [field('Site', "<p><a href=\"https://site.example/\">#{'a' * 12_000}</a> and more</p>")])
      )

      get "/api/v1/accounts/#{actor.id}"

      value = response.parsed_body['fields'].first['value']
      expect(value).to match(/\A<a href="https:\/\/site\.example\/"[^<>]*>a+<\/a>\z/)
    end
  end

  describe 'the length of the username' do
    it 'takes in an account whose preferredUsername is 4,096 characters' do
      actor = RemoteActorRecorder.create!(document.merge('preferredUsername' => 'a' * 4_096))

      expect(actor.reload.username).to eq('a' * 4_096)
    end

    it 'does not take in an account whose preferredUsername is longer' do
      long = document.merge('preferredUsername' => 'a' * 4_097)

      expect { RemoteActorRecorder.create!(long) }.to raise_error(RemoteActorRecorder::Error, /username longer than 4096/)
      expect(ActorCreationService.create_from_activitypub_data(long)).to be_nil
      expect { ActorFetcher.new.create_actor_from_data(uri, long) }.to raise_error(ActivityPub::ActorFetchError)
      expect(Actor.where(ap_id: uri)).not_to exist
    end

    it 'does not take in an account without a preferredUsername whose id ends in a longer name' do
      long_uri = "https://origin.example/users/#{'a' * 4_097}"
      long = document.except('preferredUsername').merge('id' => long_uri, 'inbox' => "#{uri}/inbox")

      expect { RemoteActorRecorder.create!(long) }.to raise_error(RemoteActorRecorder::Error)
      expect(Actor.where(ap_id: long_uri)).not_to exist
    end

    it 'does not apply an update that carries such a preferredUsername' do
      actor = RemoteActorRecorder.create!(document)

      expect { RemoteActorRecorder.update!(actor, document.merge('preferredUsername' => 'a' * 4_097, 'name' => 'Renamed')) }
        .to raise_error(RemoteActorRecorder::Error)
      expect(actor.reload).to have_attributes(username: 'dana', display_name: 'Dana')
    end

    it 'does not take in an account whose handle in webfinger, confirmed by WebFinger, has a longer name' do
      long_name = 'a' * 4_097
      stub_webfinger("#{long_name}@wide.example" => uri)

      expect { RemoteActorRecorder.create!(document.merge('webfinger' => "acct:#{long_name}@wide.example")) }
        .to raise_error(RemoteActorRecorder::Error, /username longer than 4096/)
      expect(Actor.where(ap_id: uri)).not_to exist
    end
  end
end
