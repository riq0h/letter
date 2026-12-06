# frozen_string_literal: true

require 'rails_helper'

# 同じ出来事の通知は1件だけ。2度目は一意索引で止まり、元の記録(メンション)の保存は失敗させない
RSpec.describe 'Duplicate notifications' do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:actor, local: true) }
  let(:author) { create(:actor, :remote) }
  let(:status) { create(:activity_pub_object, :note, :remote, actor: author) }

  it 'keeps one notification when the same mention is recorded again' do
    Mention.create!(actor: owner, object: status).delete

    expect { Mention.create!(actor: owner, object: status) }.not_to raise_error
    expect(Notification.where(account: owner, notification_type: 'mention').count).to eq(1)
    expect(Mention.where(actor: owner, object: status).count).to eq(1)
  end
end
