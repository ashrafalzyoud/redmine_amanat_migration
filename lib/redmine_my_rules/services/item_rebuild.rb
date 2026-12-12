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

      def unpaid_for(observed, referral, paid)
        referral.zero? && paid.zero? ? observed : referral - paid
      end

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

      # Tender branches (item <- companies <- payments): the values every level
      # stores, rebuilt straight from the level below with one formula:
      #   company.paid = payments in the paid status, company.unpaid = referral - paid
      #   item.referral = sum of companies' referral, item.paid / submitted likewise,
      #   item.unpaid = referral - paid, except observed while nothing is referred or paid
      #   (the workflow «الغير مسدد والمسدد تعبئة الحقول»), item.savings = 0 without referral.
      # The item's unpaid follows the workflow rule: nothing referred and nothing paid -> observed.
      # Returns the number of issues written. Writes inside the caller's transaction.
      def rebuild_tender_values(item)
        cfg = Configuration
        field = %i[observed referral paid unpaid submitted savings].to_h { |role| [role, cfg.tender_field_id(role)] }
        paid_status = cfg.id(:statuses, :paid)
        companies = ::Issue.where(parent_id: item.id, tracker_id: cfg.tender_tracker_id(:company))
        written = 0
        companies.pluck(:id).each do |company_id|
          payments = ::Issue.where(parent_id: company_id, tracker_id: cfg.tender_tracker_id(:payment))
          paid = CustomValueSum.call(scope: payments.where(status_id: paid_status), field_id: field[:paid])
          submitted = CustomValueSum.call(scope: payments, field_id: field[:submitted])
          referral = FinancialMath.decimal(::CustomValue.where(customized_type: 'Issue', customized_id: company_id,
                                                               custom_field_id: field[:referral]).pick(:value))
          TenderFinancialRefresh.send(:persist_issue_values, company_id,
                                      field[:paid] => paid.round(3), field[:submitted] => submitted.round(3),
                                      field[:unpaid] => (referral - paid).round(3))
          written += 1
        end
        totals = CustomValueSum.call_many(scope: companies, field_ids: [field[:referral], field[:paid], field[:submitted]])
        referral = totals.fetch(field[:referral])
        observed = FinancialMath.decimal(::CustomValue.where(customized_type: 'Issue', customized_id: item.id,
                                                             custom_field_id: field[:observed]).pick(:value))
        TenderFinancialRefresh.send(:persist_issue_values, item.id,
                                    field[:referral] => referral.round(3), field[:paid] => totals.fetch(field[:paid]).round(3),
                                    field[:submitted] => totals.fetch(field[:submitted]).round(3),
                                    field[:unpaid] => unpaid_for(observed, referral, totals.fetch(field[:paid])).round(3),
                                    field[:savings] => (referral.zero? ? BigDecimal('0') : (observed - referral).round(3)))
        written + 1
      end

      # { ok:, runs:, failed_issue_id:, failed_status:, message: }
      def call(item, plan: nil, runner: TenderFinancialRefresh.method(:call))
        tender = plan.nil? && item.project&.module_enabled?('tenders')
        plan ||= tender ? [item] : plan_for(item)
        failure = nil
        runs = 0
        ::Issue.transaction(requires_new: true) do
          runs += rebuild_tender_values(item) if tender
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
