# frozen_string_literal: true
require 'bigdecimal'
module RedmineMyRules
  module Services
    # Experimental fast path. Existing calculation remains the default and
    # fallback. The administrator must reconcile all balances before enabling.
    module BudgetBalance
      # projected: observed total including this save; budget: annual allocation;
      # remainder: budget - projected; cached: true when the stored 184 balance
      # was used instead of re-summing every purchase request.
      Result = Struct.new(:projected, :budget, :remainder, :over, :cached, keyword_init: true) do
        def overrun
          over ? remainder : BigDecimal('0')
        end
      end

      # The single place where the annual-allocation check is calculated, shared
      # by the item and trust scripts. Uses the stored balance when enabled and
      # consistent, otherwise sums the fallback scope in SQL. All math is BigDecimal.
      def self.evaluate(issue:, position:, observed_field:, fallback_scope:, budget_field: nil)
        # Serialize concurrent saves that draw on the same allocation before
        # anything is read, so two requests cannot both pass on a stale sum.
        # Continue with the locked row, not the copy loaded before the lock: the
        # allocation (454) it carries may have been changed while this request waited.
        locked = lock_position(position)
        position = locked if locked.respond_to?(:custom_field_value)
        new_amount = FinancialMath.decimal(issue.custom_field_value(observed_field))
        old_amount = issue.new_record? ? BigDecimal('0') : FinancialMath.decimal(issue.custom_value_for(observed_field)&.value_was)
        budget = reserve_amount(position)
        projected = projected_total(issue: issue, position: position, observed_field: observed_field, budget_field: budget_field)
        cached = !projected.nil?
        projected ||= (CustomValueSum.call(scope: fallback_scope, field_id: observed_field) + new_amount - old_amount).round(3)
        remainder = (budget - projected).round(3)
        Result.new(projected: projected, budget: budget, remainder: remainder, over: projected > budget, cached: cached)
      end

      # Row lock on the financial position (184) held until the surrounding
      # transaction ends. Every caller locks the position first, so lock order
      # is consistent. Optional (budget_position_lock) until concurrency tests
      # pass on a staging copy; the cached path always locks on its own.
      # The lock alone does not refresh a REPEATABLE READ snapshot taken earlier in
      # the transaction: the uncached SUM below can still miss a concurrent commit
      # (see IsolationGuard). The cached path reads locked rows directly, which are
      # always current reads, and is not affected.
      def self.lock_position(position)
        return false unless position
        return false unless Configuration.setting('budget_position_lock').to_s == '1'
        return false unless Issue.connection.transaction_open?

        locked = Issue.lock.find(position.id)
        IsolationGuard.advise_once
        locked || true
      end

      # Same option, for the full rebuild of a position and its reserve: the
      # annual reserve row is locked first and the position second (the order
      # the delta path uses), so two saves into one reserve rebuild one after
      # the other instead of overwriting each other's totals. A no-op unless the
      # option is on and a transaction is open. Returns true when it locked.
      def self.lock_chain(position, reserve)
        return false unless position
        return false unless Configuration.setting('budget_position_lock').to_s == '1'
        return false unless Issue.connection.transaction_open?

        Issue.lock.find(reserve.id) if reserve
        Issue.lock.find(position.id)
        true
      end

      def self.reserve_amount(position)
        return BigDecimal('0') unless position

        FinancialMath.decimal(position.custom_field_value(Configuration.id(:fields, :reserve_amount))).round(3)
      end

      # Plain decimal text for error messages and custom-field assignment.
      def self.plain(value)
        FinancialMath.decimal(value).round(3).to_s('F')
      end

      def self.projected_total(issue:, position:, observed_field:, budget_field: nil)
        return unless Configuration.setting('cached_budget_validation').to_s == '1'
        return unless position && WorkflowRunner.financial_project?(issue.project)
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
