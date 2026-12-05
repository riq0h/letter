# frozen_string_literal: true

# 他サーバの投稿(Note・Question)を保存するときの、属性と投票の組み立て。
# 受信(Create)と取得(検索・返信の取り込み・ブーストの対象・ピン留め)のどちらも、RemoteStatusImporter から使う
module RemoteObjectBuilding
  extend ActiveSupport::Concern

  private

  def remote_object_attributes(object_data, actor)
    {
      ap_id: object_data['id'],
      actor: actor,
      object_type: object_data['type'] || 'Note',
      content: object_data['content'] || '',
      content_plaintext: ActivityPub::HtmlStripper.strip(object_data['content'] || ''),
      summary: object_data['summary'],
      # 文書(contentMapなど)に言語が書かれていなければ nil のまま(既定の言語で補わない。Mastodonと同じ)
      language: ActivityPubLanguage.of(object_data),
      url: ActivityPubOrigin.http_url(object_data['url']),
      in_reply_to_ap_id: ActivityPubOrigin.value_or_id(object_data['inReplyTo']),
      conversation_ap_id: object_data['conversation'],
      published_at: parse_published_date(object_data['published']),
      sensitive: object_data['sensitive'] || false,
      visibility: determine_visibility(object_data),
      raw_data: object_data.to_json,
      local: false,
      favourites_count: extract_collection_count(object_data['likes']),
      reblogs_count: extract_collection_count(object_data['shares']),
      replies_count: extract_collection_count(object_data['replies'])
    }
  end

  # 投票を保存する。選択肢や締切が保存できない形の投票(選択肢が1つ、締切が日時として読めないなど)は、
  # 投票だけを付けない(投稿は保存する)
  def handle_poll(object, object_data)
    poll_options = object_data['oneOf'] || object_data['anyOf']
    return if poll_options.blank?

    options = Array.wrap(poll_options).grep(Hash).map do |option|
      votes = option['replies'].is_a?(Hash) ? option['replies']['totalItems'] : nil
      { 'title' => option['name'], 'votes_count' => votes.is_a?(Integer) ? votes : 0 }
    end
    total_votes = options.sum { |o| o['votes_count'] }

    poll = Poll.create!(
      object: object,
      options: options,
      expires_at: parse_poll_expiry(object_data),
      multiple: object_data['anyOf'].present?,
      hide_totals: false,
      votes_count: total_votes,
      voters_count: object_data['votersCount'] || total_votes
    )

    schedule_poll_expiration_job(poll)

    Rails.logger.info "📊 Poll created with #{options.count} options for object #{object.id}, poll ID: #{poll.id}"
    poll
  rescue ActiveRecord::RecordInvalid, ArgumentError => e
    Rails.logger.warn "⚠️ Ignored an invalid poll on #{object.ap_id}: #{e.message}"
    nil
  end

  def parse_poll_expiry(object_data)
    closed = object_data['closed']
    if closed.is_a?(String)
      Time.zone.parse(closed)
    elsif object_data['endTime'].present?
      Time.zone.parse(object_data['endTime'])
    else
      1.day.from_now
    end
  end

  def schedule_poll_expiration_job(poll)
    return unless poll.expires_at

    PollExpirationNotifyJob.set(wait_until: poll.expires_at).perform_later(poll.id)
    Rails.logger.debug { "🗳️  Poll expiration job scheduled for #{poll.expires_at}" }
  rescue StandardError => e
    Rails.logger.error "Failed to schedule poll expiration job: #{e.message}"
  end

  def extract_collection_count(collection)
    return 0 unless collection.is_a?(Hash)

    count = collection['totalItems']
    count.is_a?(Integer) && count >= 0 ? count : 0
  end
end
