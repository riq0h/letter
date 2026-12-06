# frozen_string_literal: true

require 'rails_helper'

# 宛先(to・cc)とメンションを数万ずつ並べた文書でも、公開範囲の判定はすぐに終わる
# (宛先ごとにメンションを先頭から探すと、比べる回数が両方の数の積になり、受信の処理が長く止まる)
RSpec.describe ActivityPubVisibilityHelper do
  let(:helper) { Class.new { include ActivityPubVisibilityHelper }.new }

  def visibility(object_data)
    helper.send(:determine_visibility, object_data)
  end

  it 'classifies a message with tens of thousands of recipients and mentions without delay' do
    recipients = Array.new(50_000) { |n| format('https://other.example/users/u%05d', n) }
    mentions = recipients.reverse.map { |href| { 'type' => 'Mention', 'href' => href } }

    results = Timeout.timeout(5) do
      [visibility('to' => recipients, 'tag' => mentions),
       visibility('to' => recipients, 'cc' => ['https://other.example/users/someone'], 'tag' => mentions)]
    end

    expect(results).to eq(%w[direct private])
  end
end
