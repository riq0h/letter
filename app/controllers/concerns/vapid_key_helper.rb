# frozen_string_literal: true

module VapidKeyHelper
  extend ActiveSupport::Concern

  private

  def vapid_public_key
    VapidKey.public_key
  end
end
