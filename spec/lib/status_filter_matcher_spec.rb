# frozen_string_literal: true

require 'rails_helper'

# 利用者のフィルタを投稿に当てる(MastodonのCustomFilter.apply_cached_filtersに当たる)
RSpec.describe StatusFilterMatcher do
  let(:user) { create(:actor) }
  let(:author) { create(:actor, :remote) }

  def filter_with(keywords, action: 'warn', context: %w[home], expires_at: nil, whole_word: false)
    filter = Filter.create!(actor: user, title: 'Test filter', context: context, filter_action: action,
                            expires_at: expires_at)
    Array(keywords).each { |keyword| filter.filter_keywords.create!(keyword: keyword, whole_word: whole_word) }
    filter
  end

  def post_with(content, **attributes)
    create(:activity_pub_object, :remote, actor: author, content: content, **attributes)
  end

  def results(status)
    described_class.for(user).results_for(status)
  end

  it 'matches a keyword in the text regardless of case and reports the matched text' do
    filter = filter_with('spoiler')
    result = results(post_with('<p>A big SPOILER ahead</p>')).first

    expect(result.filter).to eq(filter)
    expect(result.keyword_matches).to eq(['SPOILER'])
    expect(result.status_matches).to be_nil
  end

  it 'returns nothing for a post that matches no filter' do
    filter_with('spoiler')

    expect(results(post_with('<p>Nothing to see</p>'))).to eq([])
  end

  it 'matches a keyword in the content warning, a poll option and a media description' do
    filter_with('marmalade')
    warned = post_with('<p>one</p>', summary: 'About marmalade')
    described = post_with('<p>two</p>')
    create(:media_attachment, object: described, actor: author, description: 'A jar of marmalade')
    question = post_with('<p>three</p>', object_type: 'Question')
    create(:poll, object: question, options: [{ 'title' => 'Jam' }, { 'title' => 'Marmalade' }])

    expect([warned, described, question.reload].map { |status| results(status).size }).to eq([1, 1, 1])
  end

  it 'does not match text inside tags or across paragraphs' do
    filter_with(%w[nofollow endstart])
    status = post_with('<p>See <a href="https://site.example/" rel="nofollow">this</a> end</p><p>start</p>')

    expect(results(status)).to eq([])
  end

  it 'matches a whole-word keyword only at word boundaries' do
    filter_with('cat', whole_word: true)

    expect(results(post_with('<p>My cat sleeps</p>')).size).to eq(1)
    expect(results(post_with('<p>A new category</p>'))).to eq([])
  end

  it 'matches a whole-word keyword that starts with a symbol' do
    filter_with('#caturday', whole_word: true)

    expect(results(post_with('<p>Happy #caturday everyone</p>')).size).to eq(1)
  end

  it 'matches a post added to the filter' do
    filter = filter_with([])
    status = post_with('<p>Anything</p>')
    filter.filter_statuses.create!(status_id: status.id)
    result = results(status).first

    expect(result.keyword_matches).to be_nil
    expect(result.status_matches).to eq([status.id.to_s])
  end

  it 'ignores an expired filter' do
    filter_with('spoiler', expires_at: 1.minute.ago)

    expect(results(post_with('<p>spoiler</p>'))).to eq([])
  end

  it 'applies a filter that has not expired yet' do
    filter_with('spoiler', expires_at: 1.hour.from_now)

    expect(results(post_with('<p>spoiler</p>')).size).to eq(1)
  end

  it 'reports a match whatever the context of the filter is' do
    filter_with('spoiler', context: %w[thread])

    expect(results(post_with('<p>spoiler</p>')).size).to eq(1)
  end

  it "does not apply another account's filters" do
    Filter.create!(actor: create(:actor), title: 'Other', context: %w[home], filter_action: 'hide')
          .filter_keywords.create!(keyword: 'spoiler', whole_word: false)

    expect(results(post_with('<p>spoiler</p>'))).to eq([])
  end

  it 'applies no filter without an account' do
    filter_with('spoiler')

    expect(described_class.for(nil).results_for(post_with('<p>spoiler</p>'))).to eq([])
  end

  describe '#hidden?' do
    let(:status) { post_with('<p>spoiler</p>') }

    it 'hides a post matching a hide filter in the context of the filter' do
      filter_with('spoiler', action: 'hide', context: %w[home public])
      matcher = described_class.for(user)

      expect(matcher.hidden?(status, 'home')).to be(true)
      expect(matcher.hidden?(status, 'public')).to be(true)
      expect(matcher.hidden?(status, 'notifications')).to be(false)
    end

    it 'does not hide a post matching a warn filter' do
      filter_with('spoiler', action: 'warn')

      expect(described_class.for(user).hidden?(status, 'home')).to be(false)
    end

    it "does not hide the account's own post" do
      filter_with('spoiler', action: 'hide')
      own = create(:activity_pub_object, actor: user, content: 'spoiler')

      expect(described_class.for(user).hidden?(own, 'home')).to be(false)
    end
  end

  it 'reads the filters once for many posts' do
    filter_with(%w[spoiler leak])
    statuses = Array.new(3) { post_with('<p>spoiler</p>') }
    statuses = ActivityPubObject.includes(:media_attachments, :poll).find(statuses.map(&:id))
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] unless payload[:name] == 'SCHEMA' }

    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') do
      matcher = described_class.for(user)
      statuses.each { |status| matcher.results_for(status) }
    end

    expect(queries.size).to eq(3)
  end
end
