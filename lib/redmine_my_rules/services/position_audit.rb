# frozen_string_literal: true

require 'bigdecimal'

module RedmineMyRules
  module Services
    # Read-only audit of the financial position (tracker 184) and the annual
    # reserve (tracker 212): the stored values are compared with what the
    # calculator would compute right now. Nothing is written: the calculator is
    # called without persist, so it only fills the in-memory record, which is
    # never saved.
    module PositionAudit
      POSITION_NAME = 'حساب الموقف المالي جديد 1'
      RESERVE_NAME = 'حساب المخصص السنوي الاجمالي'
      POSITION_FIELDS = [466, 456, 458, 459, 460, 465, 488, 529, 706, 586, 707, 708, 709, 461, 468, 705, 696].freeze
      RESERVE_FIELDS = [466, 456, 458, 459, 460, 461, 468, 465, 488, 567, 696].freeze
      RATIO_FIELDS = [461, 696, 705].freeze
      TOLERANCE = BigDecimal('0.001')
      RATIO_TOLERANCE = BigDecimal('0.01')

      def self.number(value)
        text = value.to_s.strip
        text.empty? ? BigDecimal('0') : BigDecimal(text)
      rescue ArgumentError
        BigDecimal('0')
      end

      # [{ field_id:, stored:, expected: }] for every field that differs.
      def self.diff(stored, expected, fields)
        fields.filter_map do |field_id|
          limit = RATIO_FIELDS.include?(field_id) ? RATIO_TOLERANCE : TOLERANCE
          a = number(stored[field_id])
          b = number(expected[field_id])
          next if (a - b).abs < limit

          { field_id: field_id, stored: a, expected: b }
        end
      end

      def self.stored_values(issue_id, fields)
        CustomValue.where(customized_type: 'Issue', customized_id: issue_id, custom_field_id: fields)
                   .pluck(:custom_field_id, :value).to_h
      end

      def self.exposed_field?(issue, field_id)
        issue.available_custom_fields.any? { |field| field.id == field_id }
      end

      # kind: :position or :reserve. Returns the differences for one issue.
      def self.audit_issue(issue, kind)
        fields = kind == :reserve ? RESERVE_FIELDS : POSITION_FIELDS
        name = kind == :reserve ? RESERVE_NAME : POSITION_NAME
        # A field the issue's tracker does not expose cannot be assigned by the
        # calculator (custom_field_values= ignores it), so it would read back as
        # blank and be reported as a false mismatch. Compare only what it exposes.
        fields = fields.select { |field_id| exposed_field?(issue, field_id) }
        stored = stored_values(issue.id, fields)
        FinancialPositionCalculator.call(issue, name)
        expected = fields.to_h { |field_id| [field_id, issue.custom_field_value(field_id)] }
        diff(stored, expected, fields)
      end
    end
  end
end
