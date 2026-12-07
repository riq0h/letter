# frozen_string_literal: true

class ReblogFetchJob < ApplicationJob
  queue_as :default
  # ブーストされた投稿の元のサーバが一時的に応答しなかったときは、間を広げながら取り直す
  retry_on ActivityPubHttpClient::TemporaryFailure, wait: RemoteFetchBackoff::PROCESSING_WAIT,
                                                    attempts: RemoteFetchBackoff::PROCESSING_RETRIES + 1 do |job, error|
    Rails.logger.warn "📢 Gave up fetching a boosted post for #{job.arguments.first['id']}: #{error.message}"
  end
  discard_on ActiveRecord::RecordNotFound

  def perform(activity_data, sender_id)
    @activity = activity_data
    @sender = Actor.find(sender_id)

    object_ap_id = extract_object_ap_id
    return unless object_ap_id

    target_object = find_or_fetch_target(object_ap_id)
    return unless target_object && announceable?(target_object)

    reblog = Reblog.record_remote(actor: @sender, object: target_object, ap_id: @activity['id'])
    Rails.logger.info "📢 Reblog created: #{reblog.id} for object #{target_object.id}" if reblog
  end

  private

  # 公開・未収載の投稿と、ブーストした本人の投稿だけ(MastodonのActivityPub::Activity::Announce#announceable?と同じ)
  def announceable?(target_object)
    target_object.actor_id == @sender.id || target_object.publicly_accessible?
  end

  def extract_object_ap_id
    object = @activity['object']
    case object
    when String then object
    when Hash then object['id']
    end
  end

  def find_or_fetch_target(ap_id)
    ActivityPubObject.find_by(ap_id: ap_id) ||
      Search::RemoteResolverService.new.resolve_remote_status(ap_id, temporary_failure: true)
  end
end
