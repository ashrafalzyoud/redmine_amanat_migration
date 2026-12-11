# frozen_string_literal: true

require 'bigdecimal'

module RedmineMyRules
  module Services
    module FinancialMath
      module_function

      # Financial rollups persist values rounded to three decimal places. Use
      # the same representation when comparing calculated and stored values.
      def decimal(value)
        BigDecimal(value.to_s.presence || '0')
      end

      # Lenient variant for legacy paths that used String#to_f: blank or
      # unparsable text counts as zero instead of raising.
      def decimal_or_zero(value)
        decimal(value)
      rescue ArgumentError, TypeError
        BigDecimal('0')
      end

      def stored_value(value)
        decimal(value).round(3).to_s('F')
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
