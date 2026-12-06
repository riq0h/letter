# frozen_string_literal: true

require 'rails_helper'

# contextが未設定のフィルタが返す空の配列は、フィルタごとに別のもの
RSpec.describe Filter do
  it 'does not share the default context between filters' do
    first = described_class.new
    first.context << 'home'

    expect(described_class.new.context).to eq([])
  end
end
