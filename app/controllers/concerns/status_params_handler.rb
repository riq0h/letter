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
end
