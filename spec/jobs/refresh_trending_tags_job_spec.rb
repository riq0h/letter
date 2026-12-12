# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RefreshTrendingTagsJob do
  # 登録が無いと、トレンドの集計はキャッシュが切れるたびに要求の中で流れる
  it 'is scheduled every hour in the low priority queue' do
    options = YAML.load_file(Rails.root.join('config/recurring.yml'), aliases: true).dig('production', 'refresh_trending_tags')
    task = SolidQueue::RecurringTask.from_configuration('refresh_trending_tags', **options.symbolize_keys)

    expect(task).to be_valid
    expect(task).to have_attributes(class_name: 'RefreshTrendingTagsJob', queue_name: 'low_priority')
    expect(options['schedule']).to match(/\Aevery hour at minute \d+\z/)
  end
end
