# frozen_string_literal: true

require 'rails_helper'

# 過去の時刻から作るIDは、文字列として比べても時刻の順に並ぶ
RSpec.describe Letter::Snowflake do
  it 'makes an id that carries the given time' do
    time = Time.utc(2024, 5, 1, 12, 0, 0)

    expect(described_class.extract_timestamp(described_class.generate_backdated(time))).to be_within(1.second).of(time)
  end

  it 'orders ids by time when they are compared as strings' do
    times = [Time.utc(2012, 1, 1), Time.utc(2019, 6, 1), Time.utc(2022, 3, 1), Time.utc(2025, 8, 1)]
    ids = times.map { |time| described_class.generate_backdated(time) }

    expect(ids.last(2)).to eq(ids.last(2).sort)
    expect(ids.first(2).max).to be < ids[2]
    expect(ids.map(&:length).uniq).to eq([17])
    expect(ids).to all(be < described_class.generate)
  end

  it 'keeps a time before the epoch at the oldest sortable day' do
    id = described_class.generate_backdated(Time.utc(2010, 1, 1))

    expect(id.length).to eq(17)
    expect(described_class.extract_timestamp(id)).to be_between(Time.utc(2021, 1, 15), Time.utc(2021, 1, 17))
  end
end
