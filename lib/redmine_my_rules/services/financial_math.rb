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

      # Exact replacement for the legacy `value.to_f.round(3)` idiom in the
      # workflow scripts: blank or unparsable text is 0, the result is a
      # BigDecimal rounded to `places`, never a Float.
      def money(value, places = 3)
        decimal_or_zero(value).round(places)
      end

      # Plain decimal text ("1500.0", never "0.15e4") for messages and for values
      # assigned to custom fields. BigDecimal#to_s alone would print scientific form.
      def text(value, places = 3)
        money(value, places).to_s('F')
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
