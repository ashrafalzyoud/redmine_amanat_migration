# frozen_string_literal: true

require 'bigdecimal'

module RedmineMyRules
  module Services
    module FinancialMath
      module_function

      # Financial rollups persist values rounded to three decimal places. Use
      # the same representation when comparing calculated and stored values.
      def decimal(value)
        BigDecimal(value.to_s.strip.empty? ? '0' : value.to_s)
      end

      def stored_value(value)
        decimal(value).round(3)
      end

      # Treat equivalent decimal strings as unchanged; blank values still need
      # a row so downstream custom-field reads can distinguish missing data.
      def same_numeric_value?(left, right)
        return false if left.nil? || left.to_s.strip.empty?

        BigDecimal(left.to_s) == BigDecimal(right.to_s)
      rescue ArgumentError
        left.to_s == right.to_s
      end
    end
  end
end
