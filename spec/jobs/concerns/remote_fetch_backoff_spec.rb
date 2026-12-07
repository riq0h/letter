# frozen_string_literal: true

require 'rails_helper'

# 他サーバから取り直すまでの間隔は、Mastodonの2倍
RSpec.describe RemoteFetchBackoff do
  # Mastodonの間隔は、受信した活動の処理が count**4 + 15 秒、取りに行くジョブが 15 + 10 * count**4 秒(どちらもゆらぎを足す)
  it 'waits twice as long as Mastodon before each retry' do
    expect(described_class.processing_wait(0)).to be_between(30.seconds, 50.seconds)
    expect(described_class.processing_wait(7)).to be_between(2 * ((7**4) + 15), (2 * ((7**4) + 15)) + 160)
    expect(described_class.pull_wait(0)).to eq(30.seconds)
    expect(described_class.pull_wait(2)).to be_between(350.seconds, 670.seconds)
  end

  it 'waits longer on each retry' do
    waits = (1..8).map { |executions| described_class::PROCESSING_WAIT.call(executions) }

    expect(waits.each_cons(2)).to all(satisfy { |earlier, later| later >= earlier - 40.seconds })
    expect(waits.sum).to be_between(2.5.hours, 3.hours)
  end
end
