# frozen_string_literal: true

class StatusEdit < ApplicationRecord
  include SnowflakeIdGeneration

  belongs_to :object, class_name: 'ActivityPubObject', primary_key: :id

  # 編集履歴の版のカスタム絵文字は、投稿者のサーバのものを先に探す(serialized_emojis)
  delegate :actor, to: :object, allow_nil: true

  # Rails 8のJSONフィールド定義
  attribute :media_ids, :json, default: -> { [] }
  attribute :media_descriptions, :json, default: -> { [] }
  attribute :poll_options, :json, default: -> { [] }

  validates :created_at, presence: true

  scope :recent, -> { order(created_at: :desc) }
  scope :for_object, ->(object_id) { where(object_id: object_id) }

  before_validation :set_defaults, on: :create
  before_validation :generate_snowflake_id, on: :create

  # 編集履歴エントリを作成。at は、その編集が行われた時刻(省けば今)
  def self.create_snapshot(object, at: nil)
    # 投票情報を保存
    poll_options_data = []
    poll_options_data = object.poll.options.pluck('title') if object.poll.present?
    media = object.ordered_media_attachments

    create!(
      object: object,
      content: object.content,
      content_plaintext: object.content_plaintext,
      summary: object.summary,
      sensitive: object.sensitive,
      language: object.language,
      media_ids: media.map(&:id),
      media_descriptions: media.map(&:description),
      poll_options: poll_options_data,
      created_at: at
    )
  end

  # その時点で載っていた添付を、載っていた順に、その時点の代替テキストと組にして返す
  # (MastodonのStatusEdit#ordered_media_attachmentsと同じ)
  def media_with_descriptions
    return [] if media_ids.blank?

    by_id = MediaAttachment.where(id: media_ids).index_by(&:id)
    descriptions = Array(media_descriptions)
    media_ids.each_with_index.filter_map do |media_id, index|
      attachment = by_id[media_id.to_i]
      next if attachment.nil?

      [attachment, index < descriptions.size ? descriptions[index] : attachment.description]
    end
  end

  private

  def set_defaults
    self.created_at ||= Time.current
  end
end
