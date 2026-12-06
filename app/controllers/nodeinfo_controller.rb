# frozen_string_literal: true

class NodeinfoController < ApplicationController
  skip_before_action :verify_authenticity_token

  # 返す版。/nodeinfo/2.0 には2.0の形(software は name と version だけ)、/nodeinfo/2.1 には2.1の形の文書を返す
  VERSIONS = %w[2.0 2.1].freeze

  # GET /nodeinfo/2.0, /nodeinfo/2.1
  def show
    version = VERSIONS.include?(params[:version]) ? params[:version] : VERSIONS.last
    render json: Rails.cache.fetch("nodeinfo:#{version}", expires_in: 15.minutes) { build_nodeinfo_response(version) },
           content_type: 'application/json; charset=utf-8'
  end

  private

  def build_nodeinfo_response(version)
    domain = Rails.application.config.activitypub.domain

    {
      version: version,
      software: software_info(version),
      protocols: ['activitypub'],
      services: {
        outbound: [],
        inbound: []
      },
      usage: calculate_usage_stats,
      openRegistrations: false,
      metadata: build_metadata.merge(
        domain: domain,
        baseUrl: "#{Rails.application.config.activitypub.protocol}://#{domain}"
      )
    }
  end

  # 2.1で増えた homepage と repository は、2.0の文書には入れない(2.0のスキーマに無い)
  def software_info(version)
    software = { name: 'letter', version: '0.1' }
    return software if version == '2.0'

    software.merge(homepage: InstanceConfig::REPOSITORY_URL, repository: InstanceConfig::REPOSITORY_URL)
  end

  def calculate_usage_stats
    # INDEXED BYで被覆部分インデックスidx_objects_local_counts（20260616000001）を明示する。
    # 明示しないとプランナがobject_type先頭のインデックスを誤選択し、
    # 41万件走査+テーブル参照でlocalPostsのCOUNTが21秒かかる（local subsetは約6000行）
    local_scope = ActivityPubObject.local.from(Arel.sql('"objects" INDEXED BY "idx_objects_local_counts"'))
    {
      users: calculate_user_stats,
      localPosts: local_scope.notes.count,
      localComments: local_scope.where.not(in_reply_to_ap_id: nil).count
    }
  end

  def calculate_user_stats
    {
      total: Actor.local.count,
      activeMonth: Actor.local.where('updated_at > ?', 1.month.ago).count,
      activeHalfyear: Actor.local.where('updated_at > ?', 6.months.ago).count
    }
  end

  def build_metadata
    base_metadata.merge(
      features: supported_features,
      instance: instance_metadata
    )
  end

  def base_metadata
    {
      nodeName: InstanceConfig.get('instance_name') || Rails.application.config.instance_name,
      nodeDescription: InstanceConfig.get('instance_description') || Rails.application.config.instance_description,
      maintainer: maintainer_info,
      langs: Rails.application.config.activitypub.supported_locales,
      tosUrl: nil,
      privacyPolicyUrl: nil,
      impressumUrl: nil,
      repositoryUrl: InstanceConfig::REPOSITORY_URL,
      feedbackUrl: "#{InstanceConfig::REPOSITORY_URL}/issues",
      disableRegistration: true,
      disableLocalTimeline: false,
      disableGlobalTimeline: false,
      emailRequiredForSignup: false,
      enableHcaptcha: false,
      enableRecaptcha: false,
      maxNoteTitleLength: 100,
      maxNoteTextLength: Rails.application.config.activitypub.character_limit,
      maxCwLength: 500,
      enableEmail: false,
      enableServiceWorker: false,
      proxyAccountName: nil,
      themeColor: '#1f2937',
      iconUrl: instance_icon_url
    }
  end

  def maintainer_info
    {
      name: InstanceConfig.get('instance_maintainer') || Rails.application.config.instance_maintainer,
      email: InstanceConfig.get('instance_contact_email') || Rails.application.config.instance_contact_email
    }
  end

  def supported_features
    %w[
      activitypub
      federation
      long_posts
      media_attachments
      mentions
      hashtags
    ]
  end

  def instance_icon_url
    base_url = "#{Rails.application.config.activitypub.protocol}://#{Rails.application.config.activitypub.domain}"
    icon_path = Rails.public_path.join('instance.png')
    File.exist?(icon_path) ? "#{base_url}/instance.png" : nil
  end

  def instance_metadata
    {
      maxAccounts: Rails.application.config.activitypub.max_accounts,
      currentAccounts: Actor.local.count,
      motto: InstanceConfig.get('instance_description') || Rails.application.config.instance_description
    }
  end
end
