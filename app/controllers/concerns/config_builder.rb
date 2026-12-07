# frozen_string_literal: true

module ConfigBuilder
  extend ActiveSupport::Concern

  private

  def build_base_config
    build_instance_config_hash.merge(build_r2_settings)
  end

  # 設定画面に出す値。保存した値が無ければ、ほかの画面・API・NodeInfo と同じ未設定のときの値(InstanceConfig.get)。
  # 画面だけの既定値を出すと、一度保存したときにその値が保存されてしまう
  def build_instance_config_hash
    {
      instance_name: InstanceConfig.get('instance_name'),
      instance_description: InstanceConfig.get('instance_description'),
      instance_contact_email: InstanceConfig.get('instance_contact_email'),
      instance_maintainer: InstanceConfig.get('instance_maintainer'),
      background_color: InstanceConfig.get('background_color'),
      blog_footer: InstanceConfig.get('blog_footer'),
      interaction_client_url: InstanceConfig.get('interaction_client_url')
    }
  end

  # 秘密鍵は値を持たせず、設定してあるかどうかだけを渡す(画面は伏せ字を出すだけ)
  def build_r2_settings
    {
      r2: {
        s3_enabled: ENV['S3_ENABLED'] == 'true',
        s3_endpoint: ENV.fetch('S3_ENDPOINT', nil),
        s3_bucket: ENV.fetch('S3_BUCKET', nil),
        r2_access_key_id: ENV.fetch('R2_ACCESS_KEY_ID', nil),
        r2_secret_access_key: ENV['R2_SECRET_ACCESS_KEY'].present?,
        s3_alias_host: ENV.fetch('S3_ALIAS_HOST', nil)
      }
    }
  end
end
