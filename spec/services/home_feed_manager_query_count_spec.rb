# frozen_string_literal: true

require 'rails_helper'

# 受け取った投稿をホームに入れるかの判定は、ローカルのユーザ・作者のフォロー・フォロー中のタグとの照合の
# 3回の問い合わせで済む(リレーから届く投稿の多くは、フォローしていない人のもので、ホームに入らない)
RSpec.describe HomeFeedManager do
  let!(:user) { create(:actor, local: true) }
  let(:stranger) { create(:actor, :remote) }

  def queries_during(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
    count
  end

  it 'decides about a post of someone nobody here follows with three queries' do
    FollowedTag.create!(actor: user, tag: create(:tag, name: 'cats'))
    create(:follow, :accepted, actor: user, target_actor: create(:actor, :remote))
    status = create(:activity_pub_object, :note, :remote, actor: stranger)

    expect(queries_during { described_class.add_status(status) }).to eq(3)
    expect(HomeFeedEntry.count).to eq(0)
  end

  it 'still adds a post of someone nobody here follows when it has a followed tag' do
    tag = create(:tag, name: 'cats')
    FollowedTag.create!(actor: user, tag: tag)
    status = create(:activity_pub_object, :note, :remote, actor: stranger)
    create(:object_tag, object: status, tag: tag)

    described_class.add_status(status)

    expect(HomeFeedEntry.pluck(:object_id)).to eq([status.id.to_s])
  end
end
