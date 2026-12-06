# frozen_string_literal: true

class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class

  class << self
    private

    # JSONの配列を入れる列。値が無いときは既定値の写しを返す(返した配列を書き換えても、ほかのレコードに及ばない)
    def array_field(field_name, default: [])
      serialize field_name, coder: JSON

      define_method "#{field_name}=" do |value|
        super(value.is_a?(String) ? JSON.parse(value) : value)
      rescue JSON::ParserError
        super(default.dup)
      end

      define_method field_name do
        super() || default.dup
      end
    end
  end
end
