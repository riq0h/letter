# frozen_string_literal: true

# /activities/:id とoutboxに出すアクティビティ。相手のサーバへ送ったものと同じ内容にする
module ActivityDataBuilder
  extend ActiveSupport::Concern

  private

  def build_activity_data(activity)
    ActivityBuilders.build(activity)
  end
end
