# frozen_string_literal: true

module ActivityPubUtilityHelpers
  extend ActiveSupport::Concern

  private

  def parse_published_date(published_str)
    return Time.current unless published_str

    Time.zone.parse(published_str)
  rescue StandardError
    Time.current
  end

  def extract_activity_object_id(object_data)
    object_data.is_a?(Hash) ? object_data['id'] : object_data
  end

  def extract_domain_from_uri(uri)
    return nil unless uri

    URI.parse(uri).host
  rescue URI::InvalidURIError
    nil
  end
end
