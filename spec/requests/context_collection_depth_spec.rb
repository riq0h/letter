# frozen_string_literal: true

require 'rails_helper'

# 投稿が context(FEP-7888)として名乗るコレクションには、その投稿が載っている。
# 根から返信を集める深さと、投稿が根をたどる深さを同じにする
RSpec.describe 'Context collection depth', type: :request do
  let(:author) { create(:actor, local: true) }
  let(:root) { create(:activity_pub_object, :note, actor: author, visibility: 'public') }

  it 'lists a reply seven levels below the root, which names this context' do
    deepest = (1..7).reduce(root) do |parent, _|
      create(:activity_pub_object, :note, actor: author, visibility: 'public', in_reply_to_ap_id: parent.ap_id)
    end
    expect(deepest.fep7888_context_uri).to eq("#{Rails.application.config.activitypub.base_url}/contexts/#{root.id}")

    get "/contexts/#{root.id}"

    expect(JSON.parse(response.body)['orderedItems']).to include(deepest.ap_id) # rubocop:disable Rails/ResponseParsedBody
  end
end
