# frozen_string_literal: true

# Organizer・Interactorの結果オブジェクトの基底クラス
# それぞれのResult classはこれを継承し、固有の属性(activity/object/status/follow/resultsなど)を追加する
class OrganizerResult
  attr_reader :success, :error

  def initialize(success:, error: nil)
    @success = success
    @error = error
    freeze
  end

  def success?
    success
  end

  def failure?
    !success
  end
end
