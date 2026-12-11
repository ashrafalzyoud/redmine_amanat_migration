# frozen_string_literal: true
require 'bigdecimal'
module RedmineMyRules
  module Services
    # Experimental fast path. Existing calculation remains the default and
    # fallback. The administrator must reconcile all balances before enabling.
    module BudgetBalance
      def self.projected_total(issue:, position:, observed_field:, budget_field: nil)
        return unless Configuration.setting('cached_budget_validation').to_s == '1'
        return unless position && issue.project&.module_enabled?('tenders')
        return unless Issue.connection.transaction_open?
        return unless (Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)).include?(issue.tracker_id.to_i)
        return if !issue.new_record? && %w[project_id tracker_id parent_id].any? { |key| issue.public_send("#{key}_changed?") }
        return unless position.custom_field_value(448).to_i == issue.tracker_id.to_i
        if budget_field && !issue.new_record?
          return if issue.custom_field_value(budget_field).to_s != issue.custom_value_for(budget_field)&.value_was.to_s
        end
        Issue.lock.find(position.id)
        fields = [456, 468, Configuration.id(:fields, :reserve_amount)]
        rows = CustomValue.where(customized_type: 'Issue', customized_id: position.id, custom_field_id: fields).lock.to_a
        return unless rows.size == fields.uniq.size && rows.map(&:custom_field_id).uniq.size == fields.uniq.size
        values = rows.to_h { |row| [row.custom_field_id, BigDecimal(row.value.to_s)] }
        used = values.fetch(456)
        return unless values.fetch(fields.last) - used == values.fetch(468)
        old = issue.new_record? ? BigDecimal('0') : BigDecimal(issue.custom_value_for(observed_field)&.value_was.to_s.presence || '0')
        new_amount = BigDecimal(issue.custom_field_value(observed_field).to_s.presence || '0')
        issue.instance_variable_set(:@redmine_cached_budget_used, true)
        (used + new_amount - old).round(3)
      rescue ArgumentError, KeyError
        nil
      end
    end
  end
end
