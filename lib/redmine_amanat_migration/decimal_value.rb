# frozen_string_literal: true

require 'bigdecimal'

module RedmineAmanatMigration
  # Exact decimal parsing for pre-flight money checks. Unlike Float(), it never
  # rounds through binary floating point. Invalid or blank text gives nil.
  module DecimalValue
    module_function

    def parse(text)
      value = BigDecimal(text.to_s.strip)
      value.nan? || value.infinite? ? nil : value
    rescue ArgumentError, TypeError
      nil
    end

    def positive?(text)
      value = parse(text)
      !value.nil? && value.positive?
    end

    def negative?(text)
      value = parse(text)
      !value.nil? && value.negative?
    end
  end
end
