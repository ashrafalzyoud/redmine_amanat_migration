# frozen_string_literal: true

module RedmineMyRules
  module Patches
    module IssueCallbacksPatch
      private

      # A child save can make Redmine save the parent to update derived fields.
      def recalculate_attributes_for(issue_id)
        WorkflowRunner.with_recalculated_parent(issue_id) { super }
      end

      def auto_watcher?(user)
        return false if @redmine_my_rules_watchers_managed && !user.admin?

        super
      end
    end

    module IssuePatch
      def self.included(base)
        base.before_validation :redmine_my_rules_validate_advance_receipt
        base.after_save :redmine_my_rules_update_advance_receipt_balance
      end

      # Used by the migrated workflow scripts.
      def redmine_my_rules_no_open_descendants?
        Services::IssueTree.no_open_descendants?(self)
      end

      private

      def redmine_my_rules_validate_advance_receipt
        remove_instance_variable(:@redmine_my_rules_receipt_balance) if defined?(@redmine_my_rules_receipt_balance)
        return if RedmineMyRules.workflows_suppressed?
        return if instance_variable_defined?(:@redmine_my_rules_skip_workflows)

        rule = Rules::Rollups::AdvanceReceiptRollup
        return unless rule.enabled?(self) && parent

        check = Services::AdvanceReceiptCheck.evaluate(
          old_amount: custom_value_for(rule::AMOUNT_FIELD_ID).try(&:value),
          amount: rule.receipt_amount(self),
          balance_reader: -> { parent.custom_field_value(rule.balance_field_id) },
          paid_reader: -> { parent.custom_field_value(rule.paid_amount_field_id) }
        )
        return if check.status == :unchanged

        if check.status == :exceeds
          errors.add(:base, 'قيمة وصل المقبوضات تتجاوز المبلغ المتبقي من قيمة الاحالة لصرف السلفة وقيمتها')
          errors.add(:base, check.balance.to_s('F'))
          return
        end

        @redmine_my_rules_receipt_balance = check.remainder
      end

      def redmine_my_rules_update_advance_receipt_balance
        if RedmineMyRules.workflows_suppressed?
          remove_instance_variable(:@redmine_my_rules_receipt_balance) if defined?(@redmine_my_rules_receipt_balance)
          return
        end

        if instance_variable_defined?(:@redmine_my_rules_skip_workflows)
          remove_instance_variable(:@redmine_my_rules_receipt_balance) if defined?(@redmine_my_rules_receipt_balance)
          return
        end

        return unless defined?(@redmine_my_rules_receipt_balance)

        field_id = Rules::Rollups::AdvanceReceiptRollup.balance_field_id
        CustomValue.where(customized_type: 'Issue', customized_id: parent_id, custom_field_id: field_id)
                   .update_all(value: Services::FinancialMath.stored_value(@redmine_my_rules_receipt_balance), updated_on: Time.current)
        Issue.where(id: parent_id).update_all(updated_on: Time.current)
      end

    end
  end
end
