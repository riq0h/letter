# frozen_string_literal: true

module UrlBuildable
  extend ActiveSupport::Concern

  private

  def build_url_from_config
    Rails.application.config.activitypub.base_url
  end
end
