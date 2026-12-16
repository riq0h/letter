# frozen_string_literal: true

require 'rails_helper'

# こちらのだれとも関わりのないCreateは保存しない
RSpec.describe CreateActivityOrganizer do
  let(:public_uri) { 'https://www.w3.org/ns/activitystreams#Public' }
  let!(:local_user) { create(:actor, local: true) }
  let(:sender) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/hanako') }
  let(:object_uri) { 'https://remote.example/notes/1' }

  def activity(overrides = {})
    object = {
      'id' => object_uri, 'type' => 'Note', 'attributedTo' => sender.ap_id, 'content' => '<p>hello</p>',
      'published' => Time.current.iso8601, 'to' => [public_uri], 'cc' => ["#{sender.ap_id}/followers"]
    }.merge(overrides)
    { 'type' => 'Create', 'actor' => sender.ap_id, 'object' => object }
  end

  def stored?
    ActivityPubObject.exists?(ap_id: object_uri)
  end

  def follow!(target)
    create(:follow, :accepted, actor: local_user, target_actor: target)
  end

  it 'drops a public post from an account nobody here follows, and notes it in the log once' do
    allow(Rails.logger).to receive(:info).and_call_original

    result = described_class.call(activity, sender)

    expect(result).to be_success
    expect(result.object).to be_nil
    expect(stored?).to be false
    expect(Rails.logger).to have_received(:info).with(a_string_including('Ignored Create unrelated', object_uri)).once
  end

  it 'does not count a follow request that is still pending' do
    create(:follow, actor: local_user, target_actor: sender, accepted: false)

    described_class.call(activity, sender)

    expect(stored?).to be false
  end

  it 'stores a post from a followed account' do
    follow!(sender)

    expect(described_class.call(activity, sender).object).to be_a(ActivityPubObject)
  end

  it 'stores a post that came through a subscribed relay' do
    relay = create(:relay, :accepted)

    object = described_class.call(activity, sender, preserve_relay_info: relay).object

    expect(object.relay_id).to eq(relay.id)
  end

  it 'drops a post that came through a relay set to send only' do
    relay = create(:relay, :accepted, direction: 'broadcast')

    result = described_class.call(activity, sender, preserve_relay_info: relay)

    expect(result).to be_success
    expect(stored?).to be false
  end

  it 'stores a post of a followed account that came through a send-only relay, not as a relayed post' do
    relay = create(:relay, :accepted, direction: 'broadcast')
    follow!(sender)

    object = described_class.call(activity, sender, preserve_relay_info: relay).object

    expect(object).to be_a(ActivityPubObject)
    expect(object.relay_id).to be_nil
  end

  it 'stores a reply to a local post' do
    parent = create(:activity_pub_object, actor: local_user, local: true)

    described_class.call(activity('inReplyTo' => parent.ap_id), sender)

    expect(stored?).to be true
  end

  it 'stores a reply to a post of a followed account' do
    followed = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/taro')
    follow!(followed)
    parent = create(:activity_pub_object, actor: followed, local: false, ap_id: 'https://other.example/notes/9')

    described_class.call(activity('inReplyTo' => parent.ap_id), sender)

    expect(stored?).to be true
  end

  it 'drops a reply to a post of an account nobody here follows' do
    stranger = create(:actor, :remote, domain: 'other.example', ap_id: 'https://other.example/users/taro')
    parent = create(:activity_pub_object, actor: stranger, local: false, ap_id: 'https://other.example/notes/9')

    described_class.call(activity('inReplyTo' => parent.ap_id), sender)

    expect(stored?).to be false
  end

  it 'stores a post addressed to a local account' do
    described_class.call(activity('cc' => [local_user.ap_id]), sender)

    expect(stored?).to be true
  end

  it 'stores a post that mentions a local account' do
    mention = { 'type' => 'Mention', 'href' => local_user.ap_id, 'name' => "@#{local_user.username}" }

    described_class.call(activity('tag' => [mention]), sender)

    expect(stored?).to be true
  end

  it 'stores a post that quotes a local post' do
    quoted = create(:activity_pub_object, actor: local_user, local: true)

    described_class.call(activity('quoteUrl' => quoted.ap_id), sender)

    expect(stored?).to be true
  end

  it 'stores a post delivered to the personal inbox of a local account' do
    described_class.call(activity, sender, delivered_to: local_user)

    expect(stored?).to be true
  end

  it 'stores a post that was fetched on purpose' do
    described_class.call(activity, sender, fetched: true)

    expect(stored?).to be true
  end

  describe 'a followers-only post' do
    let(:followers_only) { { 'to' => ["#{sender.ap_id}/followers"], 'cc' => [] } }

    it 'is dropped when it only replies to a local post' do
      parent = create(:activity_pub_object, actor: local_user, local: true)

      described_class.call(activity(followers_only.merge('inReplyTo' => parent.ap_id)), sender)

      expect(stored?).to be false
    end

    it 'is stored when the author is followed' do
      follow!(sender)

      described_class.call(activity(followers_only), sender)

      expect(stored?).to be true
    end
  end

  describe 'a direct post' do
    let(:stranger_uri) { 'https://other.example/users/taro' }

    it 'is dropped when it is addressed to someone else, even from a followed account' do
      follow!(sender)
      mention = { 'type' => 'Mention', 'href' => stranger_uri, 'name' => '@taro@other.example' }

      described_class.call(activity('to' => [stranger_uri], 'cc' => [], 'tag' => [mention]), sender)

      expect(stored?).to be false
    end

    it 'is stored when it is addressed to a local account' do
      mention = { 'type' => 'Mention', 'href' => local_user.ap_id, 'name' => "@#{local_user.username}" }

      object = described_class.call(activity('to' => [local_user.ap_id], 'cc' => [], 'tag' => [mention]), sender).object

      expect(object.visibility).to eq('direct')
    end
  end

  describe 'object types' do
    before { follow!(sender) }

    it 'ignores a type that is not a post' do
      result = described_class.call(activity('type' => 'ChatMessage'), sender)

      expect(result).to be_success
      expect(stored?).to be false
    end

    it 'stores an Article as a Note with its title and a link to its page' do
      article = activity('type' => 'Article', 'name' => 'Tea & <cake>', 'summary' => 'About tea',
                         'content' => '<p>a very long body</p>', 'url' => 'https://remote.example/blog/tea')

      object = described_class.call(article, sender).object

      expect(object.object_type).to eq('Note')
      expect(object.content).to include('<strong>Tea &amp; &lt;cake&gt;</strong>', 'About tea',
                                        '<a href="https://remote.example/blog/tea"')
      expect(object.content).not_to include('a very long body')
      expect(object.summary).to be_nil
      expect(object.url).to eq('https://remote.example/blog/tea')
    end

    it 'stores a Page as a Note that links to its id' do
      object = described_class.call(activity('type' => 'Page', 'name' => 'A thread'), sender).object

      expect(ActivityPubObject.where(object_type: %w[Note Question])).to include(object)
      expect(object.content).to include(%(<a href="#{object_uri}"))
    end
  end
end
