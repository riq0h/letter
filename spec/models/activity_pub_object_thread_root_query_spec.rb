# frozen_string_literal: true

require 'rails_helper'

# FEP-7888のcontextを求めるとき、スレッドの根までの返信先を1回の問い合わせでたどる。
# たどるのは10段まで(それより遠い根は見ない)
RSpec.describe ActivityPubObject do
  let(:author) { create(:actor, local: true) }
  let(:remote_actor) { create(:actor, :remote) }

  # 他サーバの投稿をcount件、返信でつないで作る。最後(いちばん新しい返信)を返す。i番目の投稿のcontextは contexts/i
  def remote_thread(count)
    (1..count).reduce(nil) do |parent, i|
      create(:activity_pub_object, :note, actor: remote_actor, local: false, ap_id: "https://remote.example.com/notes/#{i}",
                                          in_reply_to_ap_id: parent&.ap_id,
                                          raw_data: { context: "https://remote.example.com/contexts/#{i}" }.to_json)
    end
  end

  def queries_during(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
    count
  end

  it 'follows the replies back to the root of a deep thread with one query' do
    reply = create(:activity_pub_object, :note, actor: author, in_reply_to_ap_id: remote_thread(8).ap_id)

    expect(queries_during { expect(reply.fep7888_context_uri).to eq('https://remote.example.com/contexts/1') }).to eq(1)
  end

  it 'looks at most ten replies back' do
    reply = create(:activity_pub_object, :note, actor: author, in_reply_to_ap_id: remote_thread(12).ap_id)

    # 返信先から数えて10段目は、12件のうち3番目の投稿
    expect(reply.fep7888_context_uri).to eq('https://remote.example.com/contexts/3')
  end

  it 'stops on replies that point back at each other' do
    first = create(:activity_pub_object, :note, actor: remote_actor, local: false, ap_id: 'https://remote.example.com/notes/a',
                                                in_reply_to_ap_id: 'https://remote.example.com/notes/b',
                                                raw_data: { context: 'https://remote.example.com/contexts/a' }.to_json)
    create(:activity_pub_object, :note, actor: remote_actor, local: false, ap_id: 'https://remote.example.com/notes/b',
                                        in_reply_to_ap_id: first.ap_id,
                                        raw_data: { context: 'https://remote.example.com/contexts/b' }.to_json)
    reply = create(:activity_pub_object, :note, actor: author, in_reply_to_ap_id: first.ap_id)

    expect(reply.fep7888_context_uri).to eq('https://remote.example.com/contexts/b')
  end
end
