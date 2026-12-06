# frozen_string_literal: true

module ConfigBuilder
  extend ActiveSupport::Concern

  private

  def build_base_config
    build_instance_config_hash.merge(build_activitypub_config)
  end

  # 設定画面に出す値。保存した値が無ければ、ほかの画面・API・NodeInfo と同じ未設定のときの値(InstanceConfig.get)。
  # 画面だけの既定値を出すと、一度保存したときにその値が保存されてしまう
  def build_instance_config_hash
    {
      instance_name: InstanceConfig.get('instance_name'),
      instance_description: InstanceConfig.get('instance_description'),
      instance_contact_email: InstanceConfig.get('instance_contact_email'),
      instance_maintainer: InstanceConfig.get('instance_maintainer'),
      accent_color: '#1d4ed8',
      background_color: InstanceConfig.get('background_color'),
      blog_footer: InstanceConfig.get('blog_footer')
    }
  end

  def build_activitypub_config
    build_activitypub_settings.merge(build_r2_settings)
  end

  def build_activitypub_settings
    {
      activitypub: {
        base_url: Rails.application.config.activitypub.base_url,
        username: Rails.application.config.activitypub.username,
        ap_id: Rails.application.config.activitypub.ap_id,
        inbox_url: Rails.application.config.activitypub.inbox_url,
        outbox_url: Rails.application.config.activitypub.outbox_url
      }
    }
  end

  def build_r2_settings
    {
      r2: {
        s3_enabled: ENV['S3_ENABLED'] == 'true',
        s3_endpoint: ENV.fetch('S3_ENDPOINT', nil),
        s3_bucket: ENV.fetch('S3_BUCKET', nil),
        r2_access_key_id: ENV.fetch('R2_ACCESS_KEY_ID', nil),
        r2_secret_access_key: ENV.fetch('R2_SECRET_ACCESS_KEY', nil),
        s3_alias_host: ENV.fetch('S3_ALIAS_HOST', nil)
      }
    }
  end
end
