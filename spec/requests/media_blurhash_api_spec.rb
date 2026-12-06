# frozen_string_literal: true

require 'rails_helper'

# APIの添付の blurhash は、使える形のものだけを返し、そうでなければnullにする(クライアントが展開に失敗しないように)
RSpec.describe 'The blurhash of attachments in the API', type: :request do
  let(:author) { create(:actor, :remote, domain: 'remote.example', ap_id: 'https://remote.example/users/alice') }
  let(:status) { create(:activity_pub_object, :remote, actor: author, ap_id: 'https://remote.example/notes/1') }

  def attach(number, blurhash)
    create(:media_attachment, actor: author, object: status, remote_url: "https://files.remote.example/#{number}.png",
                              blurhash: blurhash)
  end

  it 'returns a blurhash in the right form, and null for one that is not or is missing' do
    attach(1, 'LEHV6nWB2yk8pyo0adR*.7kCMdnj')
    attach(2, '{"x" => 1}')
    attach(3, 'x' * 3000)
    attach(4, nil).update_column(:blurhash, nil)

    get "/api/v1/statuses/#{status.id}"

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['media_attachments'].pluck('blurhash')).to eq(['LEHV6nWB2yk8pyo0adR*.7kCMdnj', nil, nil, nil])
  end
end
