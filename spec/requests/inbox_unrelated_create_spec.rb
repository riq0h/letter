# frozen_string_literal: true

require 'rails_helper'

# 共有inboxに届いた、こちらのだれとも関わりのない投稿は保存しない。個人のinboxに届いたものは
# その人宛てとして保存する。記事などの種類は、題名とリンクの投稿として取り込む
RSpec.describe 'Create activities unrelated to local activity', type: :request do
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:remote) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/hanako') }
  let(:verifier) { instance_double(HttpSignatureVerifier, verify!: true) }
  let(:note_id) { 'https://remote.example/notes/1' }

  before { allow(HttpSignatureVerifier).to receive(:new).and_return(verifier) }

  def deliver(path, type, object)
    activity = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{remote.ap_id}/activities/#{SecureRandom.hex(4)}",
                 'type' => type, 'actor' => remote.ap_id, 'object' => object }
    signature = %(keyId="#{remote.ap_id}#main-key",algorithm="rsa-sha256",headers="(request-target) host date",signature="x")
    post path, params: activity.to_json,
               headers: { 'Content-Type' => 'application/activity+json', 'Signature' => signature }
  end

  def note(extra = {})
    { 'id' => note_id, 'type' => 'Note', 'attributedTo' => remote.ap_id, 'content' => '<p>Hello</p>',
      'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => Time.current.iso8601 }.merge(extra)
  end

  def stored
    ActivityPubObject.find_by(ap_id: note_id)
  end

  it 'accepts but does not store an unrelated post sent to the shared inbox' do
    deliver('/inbox', 'Create', note)

    expect(response).to have_http_status(:accepted)
    expect(stored).to be_nil
  end

  it 'stores a post sent to the shared inbox by a followed account' do
    create(:follow, :accepted, actor: owner, target_actor: remote)

    deliver('/inbox', 'Create', note)

    expect(stored).to be_present
  end

  it 'stores a post sent to the personal inbox' do
    deliver("/users/#{owner.username}/inbox", 'Create', note)

    expect(response).to have_http_status(:accepted)
    expect(stored).to be_present
  end

  describe 'an Article from a followed account' do
    before { create(:follow, :accepted, actor: owner, target_actor: remote) }

    def article(extra = {})
      note({ 'type' => 'Article', 'name' => 'Morning tea', 'content' => '<p>the whole article</p>',
             'url' => 'https://remote.example/blog/morning-tea' }.merge(extra))
    end

    it 'is listed among the posts of its author, as a title and a link' do
      deliver('/inbox', 'Create', article)

      expect(stored.object_type).to eq('Note')
      expect(stored.content).to include('<strong>Morning tea</strong>', 'href="https://remote.example/blog/morning-tea"')
      expect(remote.objects.where(object_type: %w[Note Question])).to include(stored)
    end

    it 'keeps the title and the link when the article is edited' do
      deliver('/inbox', 'Create', article)

      edited = article('name' => 'Evening tea', 'summary' => 'A calmer cup', 'updated' => 1.minute.from_now.iso8601)
      deliver('/inbox', 'Update', edited)

      expect(stored.content).to include('<strong>Evening tea</strong>', 'A calmer cup',
                                        'href="https://remote.example/blog/morning-tea"')
      expect(stored.content).not_to include('the whole article')
      expect(stored.summary).to be_nil
    end

    it 'is imported the same way when it is fetched' do
      fetched = Search::RemoteResolverService.new.send(:create_remote_object, article)

      expect(fetched.object_type).to eq('Note')
      expect(fetched.content).to include('<strong>Morning tea</strong>')
    end
  end
end
