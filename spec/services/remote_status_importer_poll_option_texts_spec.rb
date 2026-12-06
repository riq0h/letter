# frozen_string_literal: true

require 'rails_helper'

# 他サーバの投票の選択肢の文は name を読み、無ければ content を読む(Mastodonの
# ActivityPub::Parser::PollParser#options と同じ)。どちらも無い選択肢だけを捨て、投票は取り込む
RSpec.describe RemoteStatusImporter do
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }

  def option(votes, **text)
    { 'type' => 'Note', 'replies' => { 'type' => 'Collection', 'totalItems' => votes } }.merge(text.stringify_keys)
  end

  def import(options)
    question = { 'id' => 'https://remote.example/questions/1', 'type' => 'Question', 'attributedTo' => author.ap_id,
                 'content' => '<p>Tea or coffee?</p>', 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
                 'published' => Time.current.iso8601, 'endTime' => 1.day.from_now.iso8601, 'oneOf' => options }

    described_class.new(question, author).import!.poll
  end

  describe 'option texts of a poll' do
    it 'reads the text of an option from content when the option has no name' do
      poll = import([option(2, content: 'Tea'), option(1, name: '', content: 'Coffee'), option(0, name: 'Water', content: 'H2O')])

      expect(poll.options).to eq([{ 'title' => 'Tea', 'votes_count' => 2 }, { 'title' => 'Coffee', 'votes_count' => 1 },
                                  { 'title' => 'Water', 'votes_count' => 0 }])
    end

    it 'drops only the options with neither, and keeps the votes of the others' do
      poll = import([option(2, name: 'Tea'), option(7), option(4, name: ' ', content: ''), option(1, content: 'Coffee')])

      expect(poll.options).to eq([{ 'title' => 'Tea', 'votes_count' => 2 }, { 'title' => 'Coffee', 'votes_count' => 1 }])
    end
  end
end
