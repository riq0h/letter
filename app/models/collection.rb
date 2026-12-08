# frozen_string_literal: true

# 他サーバの人のコレクション(Mastodon 4.6のCollections、FEP-7aa9)のうち、このサーバのアカウントが同意して
# 載っているもの。同意したときに取得した文書から、APIで返すのに要る項目だけを持つ(Mastodonの
# ActivityPub::ProcessFeaturedCollectionService と同じ読み方)。項目のうち分かっているのは、このサーバの
# アカウントの分(同意の記録)だけ。同意がすべて無くなったら消す(FeatureAuthorization)
class Collection < ApplicationRecord
  # 名前と説明の長さの上限。Mastodonの NAME_LENGTH_HARD_LIMIT(256)と DESCRIPTION_LENGTH_HARD_LIMIT(2048)の2倍
  NAME_LIMIT = 512
  DESCRIPTION_LIMIT = 4096
  LANGUAGE_PATTERN = /\A[A-Za-z]{2,3}(?:-[A-Za-z0-9]{1,8})*\z/
  # 持ち主が変えたときに、載っている人に知らせる項目(Mastodonの NotifyOfCollectionUpdateService と同じ)
  NOTIFIED_ATTRIBUTES = %w[name description_html sensitive tag_name].freeze

  belongs_to :account, class_name: 'Actor'
  has_many :feature_authorizations, dependent: :destroy

  validates :uri, presence: true, uniqueness: true

  after_destroy :remove_notifications

  # 取得した文書が、uri のコレクションで、持ち主(owner)のものか
  def self.document_of?(json, uri:, owner:)
    json.is_a?(Hash) && json['id'] == uri && Array.wrap(json['type']).include?('FeaturedCollection') &&
      ActivityPubOrigin.value_or_id(json['attributedTo']) == owner.ap_id
  end

  # 持ち主(owner)のコレクションの文書を保存する。同じコレクションがあれば、それを文書に合わせる
  def self.record!(owner, json)
    collection = find_or_initialize_by(uri: json['id'])
    collection.account = owner
    collection.assign_activitypub(json)
    collection.save!
    collection
  rescue ActiveRecord::RecordNotUnique
    find_by!(uri: json['id'])
  end

  # 持ち主が送ってきた更新(Update)を反映する。知らせる項目が変わったときは、載っているこのサーバの
  # アカウントに通知する(前の編集の通知は置き換える。Mastodonの LocalNotificationWorker と同じ)
  def update_from_activitypub!(json)
    assign_activitypub(json)
    notify = changed.intersect?(NOTIFIED_ATTRIBUTES)
    save!
    notify_update if notify
  end

  def assign_activitypub(json)
    self.name = string_in(json['name']).to_s[0, NAME_LIMIT]
    self.description_html = description_from(json)
    self.language = language_from(json)
    self.sensitive = json['sensitive'] == true
    self.discoverable = json['discoverable'] == true
    self.url = ActivityPubOrigin.http_url(json['url']) || json['id']
    self.tag_name = tag_name_from(json['topic'])
  end

  private

  def string_in(value)
    value if value.is_a?(String)
  end

  # summaryMap の最初の言語の文か、summary(Mastodonと同じ)。長すぎるものは、整ったHTMLのまま切る
  def description_from(json)
    summary_map = json['summaryMap'].is_a?(Hash) ? json['summaryMap'] : {}
    text = string_in(summary_map.values.first) || string_in(json['summary'])
    return if text.nil?

    text.length > DESCRIPTION_LIMIT ? TruncatedHtml.close(text, limit: DESCRIPTION_LIMIT) : text
  end

  def language_from(json)
    language = json['summaryMap'].keys.first if json['summaryMap'].is_a?(Hash)
    language if language.is_a?(String) && LANGUAGE_PATTERN.match?(language)
  end

  # 主題のハッシュタグ(topic)。タグにならない名前は持たない
  def tag_name_from(topic)
    name = string_in(topic['name'])&.delete_prefix('#') if topic.is_a?(Hash)
    name if name.present? && Tag::HASHTAG_NAME_RE.match?(Tag.normalize(name))
  end

  def notify_update
    feature_authorizations.includes(:actor).find_each do |authorization|
      Notification.create_collection_update_notification(self, authorization.actor)
    end
  end

  def remove_notifications
    Notification.remove_for_activity!('Collection', id)
  end
end
