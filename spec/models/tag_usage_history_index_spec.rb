# frozen_string_literal: true

require 'rails_helper'

# その日にタグを使ったアカウントを数える問い合わせは、タグのその日の行だけを索引で読む
RSpec.describe TagUsageHistory do
  # ブロックの中で object_tags に流れた SELECT を、値を埋めた形で集める
  def object_tag_queries(&)
    queries = []
    subscriber = lambda do |*, payload|
      next unless payload[:sql].match?(/\ASELECT .*FROM "object_tags"/m)

      binds = payload[:type_casted_binds]
      binds = binds.call if binds.respond_to?(:call)
      values = Array(binds).dup
      queries << payload[:sql].gsub('?') { ObjectTag.connection.quote(values.shift) }
    end
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record', &)
    queries
  end

  it "counts today's accounts through the index on the tag and the time" do
    tag = create(:tag)
    create(:object_tag, tag: tag)

    queries = object_tag_queries { described_class.record_usage(tag) }
    plans = queries.map { |sql| ObjectTag.connection.select_rows("EXPLAIN QUERY PLAN #{sql}").flatten.join(' ') }

    expect(plans.size).to eq(1)
    expect(plans.first).to include('index_object_tags_on_tag_id_and_created_at (tag_id=? AND created_at>?)')
  end
end
