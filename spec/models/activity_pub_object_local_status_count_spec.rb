# frozen_string_literal: true

require 'rails_helper'

# 自分のサーバの投稿数の数え方
RSpec.describe ActivityPubObject, '.local_status_count' do
  let(:local_actor) { create(:actor, local: true) }
  let(:remote_actor) { create(:actor, :remote) }

  def count_queries(&)
    statements = []
    callback = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &)
    statements.grep(/SELECT COUNT\(\*\) FROM "objects"/)
  end

  before do
    create_list(:activity_pub_object, 2, :note, actor: local_actor, local: true)
    create(:activity_pub_object, :note, actor: remote_actor, local: false, ap_id: 'https://remote.example/notes/1')
  end

  it 'counts only the notes of this server' do
    expect(described_class.local_status_count).to eq(2)
  end

  it 'reads the partial index of local posts' do
    expect(count_queries { described_class.local_status_count })
      .to all(include('INDEXED BY "idx_objects_local_counts"'))
  end

  describe 'GET /api/v1/instance', type: :request do
    it 'counts the statuses with the partial index of local posts' do
      Rails.cache.delete('api:v1:instance')
      queries = count_queries { get '/api/v1/instance' }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig('stats', 'status_count')).to eq(2)
      expect(queries).not_to be_empty
      expect(queries).to all(include('INDEXED BY "idx_objects_local_counts"'))
    end
  end
end
