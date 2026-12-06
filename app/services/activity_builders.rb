# frozen_string_literal: true

# このサーバのアクティビティのActivityPub表現。相手のサーバへ送るもの(SendActivityJob)と、
# /activities/:id・outboxで公開するものを、同じ組み立てにする
module ActivityBuilders
  def self.build(activity)
    builder_for(activity).new(activity).build
  end

  def self.builder_for(activity)
    case activity.activity_type
    when 'Create' then vote?(activity) ? VoteActivityBuilder : CreateActivityBuilder
    when 'Announce' then AnnounceActivityBuilder
    when 'Update' then UpdateActivityBuilder
    when 'Delete' then DeleteActivityBuilder
    when 'Undo' then UndoActivityBuilder
    else SimpleActivityBuilder
    end
  end

  # 投票の票を送るCreateか(作るときにraw_dataへ選んだ選択肢を残している)
  def self.vote?(activity)
    return false if activity.raw_data.blank?

    JSON.parse(activity.raw_data).key?('vote_choice')
  rescue JSON::ParserError
    false
  end
end
