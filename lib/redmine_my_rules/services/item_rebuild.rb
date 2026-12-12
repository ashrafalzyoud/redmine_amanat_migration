# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Rebuilds one settlement/trust item bottom-up from its own branches, using
    # the very same refresh chain a normal save runs (so the same rules apply),
    # but without saving the item itself: its files, images and journals are not
    # touched. Order: every branch leaf first (each rebuilds its branch and the
    # item above it), once more so the item sums fresh branch totals, then one
    # branch for the referral. The chain carries on up to the position and the
    # annual reserve.
    module ItemRebuild
      OK_STATUSES = %i[success partial_success].freeze
      FORCE_PAID_IVAR = :@redmine_my_rules_force_paid

      module_function

      # Ordered issues the chain is run for. Pure planning, no writes.
      def plan_for(item, branches: nil, leaf_of: nil)
        branches ||= ::Issue.where(parent_id: item.id).order(:id).to_a.select { |i| TenderFinancialRefresh.refresh_trigger?(i) }
        leaf_of ||= lambda do |branch|
          ::Issue.where(parent_id: branch.id).order(:id).detect { |i| TenderFinancialRefresh.refresh_trigger?(i) }
        end
        leaves = branches.filter_map { |branch| leaf_of.call(branch) }
        plan = leaves.dup
        plan << leaves.last if leaves.size > 1
        plan << branches.first if branches.any?
        plan << item if plan.empty?
        plan
      end

      # { ok:, runs:, failed_issue_id:, failed_status:, message: }
      def call(item, plan: nil, runner: TenderFinancialRefresh.method(:call))
        plan ||= plan_for(item)
        failure = nil
        runs = 0
        ::Issue.transaction(requires_new: true) do
          plan.each do |issue|
            issue.instance_variable_set(FORCE_PAID_IVAR, true)
            status = runner.call(issue)
            runs += 1
            next if OK_STATUSES.include?(status)

            result = issue.instance_variable_get(TenderFinancialRefresh::RESULT_IVAR)
            failure = { issue_id: issue.id, status: status, message: result.is_a?(Hash) ? result[:message] : nil }
            raise ::ActiveRecord::Rollback
          end
        end
        return { ok: true, runs: runs } unless failure

        { ok: false, runs: runs, failed_issue_id: failure[:issue_id], failed_status: failure[:status], message: failure[:message] }
      end
    end
  end
end
