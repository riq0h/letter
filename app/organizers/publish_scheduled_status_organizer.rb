# frozen_string_literal: true

# 予約投稿を公開する。投稿はAPIからの投稿と同じ StatusCreationService で作る
# (MastodonのPublishScheduledStatusWorkerが PostStatusService を呼ぶのと同じ)。
# 一時的な失敗は例外のまま上げ、呼び出し側(ジョブ)がやり直す
class PublishScheduledStatusOrganizer
  class Result < OrganizerResult
    attr_reader :status

    def initialize(success:, status: nil, error: nil)
      @status = status
      super(success: success, error: error)
    end
  end

  def self.call(scheduled_status)
    new(scheduled_status).call
  end

  def initialize(scheduled_status)
    @scheduled_status = scheduled_status
    @actor = scheduled_status.actor
  end

  def call
    status = StatusCreationService.new(@actor, creation_options, quoted_status: quoted_status).call { claimed? }

    if status
      Rails.logger.info "Scheduled status #{@scheduled_status.id} published as status #{status.id}"
    else
      Rails.logger.info "Scheduled status #{@scheduled_status.id} is already gone, nothing published"
    end
    Result.new(success: true, status: status)
  rescue ActiveRecord::RecordInvalid => e
    discard(e.message)
  end

  private

  # 予約の記録を消せたときだけ公開する。投稿の保存と同じトランザクションの最初に消すので、
  # 2つの実行が重なっても公開するのは片方だけで、公開に失敗すれば予約は残る
  def claimed?
    ScheduledStatus.where(id: @scheduled_status.id).delete_all == 1
  end

  def creation_options
    @scheduled_status.params.merge('media_ids' => Array(@scheduled_status.media_attachment_ids))
  end

  # 予約時に指定された投稿を引用する。引用元が消えていれば引用なしで公開する
  def quoted_status
    quoted_id = @scheduled_status.params['quoted_status_id']
    ActivityPubObject.find_by(id: quoted_id) if quoted_id.present?
  end

  # 保存できない内容は何度やっても同じなので、予約を捨てる(MastodonのPublishScheduledStatusWorkerと同じ)
  def discard(error)
    Rails.logger.warn "Scheduled status #{@scheduled_status.id} discarded, it cannot be published: #{error}"
    @scheduled_status.destroy
    Result.new(success: false, error: error)
  end
end
