# frozen_string_literal: true

module AccountRelationshipActions
  extend ActiveSupport::Concern

  private

  def create_new_follow
    Rails.logger.info "🔗 Creating follow from #{current_user.username} to #{@account.username}@#{@account.domain}"

    result = FollowInteractor.follow(current_user, @account, follow_options)

    if result.success?
      Rails.logger.info "✅ Follow request created for #{@account.ap_id}"
      render json: serialized_relationship(@account)
    else
      Rails.logger.error "❌ Failed to create follow relationship: #{result.error}"
      render_validation_failed_with_details('Follow failed', [result.error])
    end
  rescue StandardError => e
    handle_general_error(e, 'follow')
  end

  # フォローの設定(Mastodonの Api::V1::AccountsController#follow と同じ)。送られてきたものだけを変える。
  # reblogs: 相手のブーストをホームに出すか。notify: 新しい投稿を通知するか。languages: ホームに出す言語(空はすべて)
  def follow_options
    options = { show_reblogs: boolean_param(:reblogs), notify: boolean_param(:notify) }.compact
    options[:languages] = Array.wrap(params[:languages]).grep(String) unless params[:languages].nil?
    options
  end

  def boolean_param(key)
    ActiveModel::Type::Boolean.new.cast(params[key])
  end

  # フォローできない相手か(Mastodonの FollowService#following_not_allowed? と同じ)。
  # ブロックしている・されている相手と、ドメインブロックしたサーバの相手
  def follow_not_allowed?
    current_user.blocking?(@account) || current_user.blocked_by?(@account) ||
      (@account.domain.present? && current_user.domain_blocking?(@account.domain.downcase))
  end
end
