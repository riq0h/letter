# frozen_string_literal: true

class ActivitiesController < ApplicationController
  include ActivityPubRequestHandling
  include ActivityDataBuilder

  skip_before_action :verify_authenticity_token
  before_action :set_activity
  before_action :ensure_activitypub_request

  # GET /activities/:id
  # ActivityPubアクティビティエンドポイント
  def show
    render json: build_activity_data(@activity),
           content_type: 'application/activity+json; charset=utf-8'
  end

  private

  def set_activity
    # IDからアクティビティを検索
    @activity = find_activity_by_id(params[:id])

    return if @activity && publicly_accessible_activity?(@activity)

    render json: { error: 'Activity not found' },
           status: :not_found,
           content_type: 'application/activity+json; charset=utf-8'
  end

  # このサーバのアクターのアクティビティで、対象投稿が非公開(フォロワー限定・DM)でないものだけ返す。
  # フォロワー限定にしたブーストのAnnounceと、それを埋め込んだ取り消し(Undo)も返さない。
  # 受信した他サーバのアクティビティは返さない。
  # 投票の票は、投票の作者にだけ送るものなので返さない(Mastodonも票をURLで公開しない)
  def publicly_accessible_activity?(activity)
    return false unless activity.local? && activity.actor&.local?
    return false if ActivityBuilders.vote?(activity)
    return false if activity.activity_type == 'Undo' && !publicly_addressed_undo?(activity)

    target = activity.object || activity.target_object
    return true unless target.is_a?(ActivityPubObject)
    return false unless target.publicly_accessible?
    return true unless activity.activity_type == 'Announce'

    Reblog::DISTRIBUTABLE_VISIBILITIES.include?(ActivityBuilders::AnnounceActivityBuilder.visibility_for(activity, target))
  end

  # 取り消し(Undo)が埋め込んだブーストのAnnounceが、Public(to・cc)に宛てたものか。
  # 宛先を持たない取り消し(フォローやお気に入りの取り消し)は、ここでは断らない
  def publicly_addressed_undo?(activity)
    undone = ActivityBuilders::UndoActivityBuilder.undone_object(activity)
    return true unless undone.is_a?(Hash) && undone['type'] == 'Announce'

    (Array(undone['to']) + Array(undone['cc'])).include?(Rails.application.config.activitypub.public_collection_url)
  end

  def find_activity_by_id(id)
    # フルap_idでの検索
    activity = Activity.find_by(ap_id: id)
    return activity if activity

    # IDでの直接検索
    Activity.find_by(id: id)
  end
end
