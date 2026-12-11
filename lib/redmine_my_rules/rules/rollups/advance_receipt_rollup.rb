# frozen_string_literal: true

module RedmineMyRules
  module Rules
    module Rollups
      # Replaces the duplicate total_value helper used by the advance receipt workflow.
      class AdvanceReceiptRollup
        TRACKER_ID = Configuration.id(:trackers, :advance_receipt)
        ENABLED_FIELD_ID = Configuration.id(:fields, :advance_receipt_enabled)
        AMOUNT_FIELD_ID = Configuration.id(:fields, :advance_receipt_amount)

        def self.receipt_amount(issue)
          Services::FinancialMath.decimal_or_zero(issue.custom_field_value(AMOUNT_FIELD_ID)).round(3)
        end

        def self.balance_field_id
          Configuration.id(:fields, :advance_referral_balance)
        end

        def self.paid_amount_field_id
          Configuration.id(:fields, :submitted_amount)
        end

        def self.enabled?(issue)
          issue.tracker_id == TRACKER_ID &&
            issue.custom_field_value(ENABLED_FIELD_ID).to_i == 1 &&
            WorkflowRunner.enabled_for_workflow_name?('سلف وصل مقبوضات', issue)
        end
      end
    end
  end
end
