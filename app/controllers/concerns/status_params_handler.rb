# frozen_string_literal: true

module StatusParamsHandler
  extend ActiveSupport::Concern

  private

  # 投稿の作成に使うパラメータ。投稿の形にするのは StatusCreationService
  def status_creation_options
    params.permit(:status, :text, :in_reply_to_id, :sensitive, :spoiler_text, :visibility, :language,
                  :quote_approval_policy,
                  media_ids: [],
                  poll: [:expires_in, :multiple, :hide_totals, { options: [] }])
  end

  # 返信先(in_reply_to_id)が、見られる投稿として見つかるか。指定が無ければ真
  # (MastodonのStatusesController#set_threadと同じく、投稿のIDで探す)
  def reply_target_visible?
    reply_id = params[:in_reply_to_id]
    return true if reply_id.blank?

    target = ActivityPubObject.where(object_type: %w[Note Question]).find_by(id: reply_id.to_s)
    target.present? && target.visible_to?(current_user)
  end
end
