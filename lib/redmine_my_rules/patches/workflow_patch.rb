# frozen_string_literal: true

module RedmineMyRules
  module Patches
    module WorkflowPatch
      def self.included(base)
        base.before_save :redmine_my_rules_run_before_save
        base.after_save :redmine_my_rules_run_after_save
        if base.name == 'Issue'
          base.before_destroy :redmine_capture_previous_membership, prepend: true
          base.after_destroy :redmine_rebuild_previous_membership
        end
        Rails.logger.info("[redmine_my_rules][callbacks] attached model=#{base.name} version=#{RedmineMyRules::BUILD_VERSION}")
      end

      private

      def redmine_capture_previous_membership
        return if redmine_my_rules_skip_workflows_for_migration?
        @redmine_previous_membership = Services::TenderFinancialRefresh.previous_membership(self)
      end

      def redmine_rebuild_previous_membership
        context = @redmine_previous_membership
        @redmine_previous_membership = nil
        Services::TenderFinancialRefresh.rebuild_previous_membership(context) if context
      end

      def redmine_my_rules_run_before_save
        return if redmine_my_rules_skip_workflows_for_migration?

        @redmine_previous_membership = nil
        if is_a?(Issue) && persisted? &&
           (%w[parent_id project_id tracker_id].any? { |key| public_send("#{key}_changed?") } ||
            (WorkflowRunner.financial_project?(project) && Services::FinancialDelta.budget_key_changed?(self)))
          old = Issue.find(id)
          @redmine_previous_membership = Services::TenderFinancialRefresh.previous_membership(old)
        end
        remove_instance_variable(:@redmine_cached_budget_used) if instance_variable_defined?(:@redmine_cached_budget_used)
        Services::PerformanceMonitor.start_save if is_a?(Issue)
        log_tender_callback(:before_save)
        @redmine_my_rules_ms = { before: 0, after: 0, refresh: 0 } if is_a?(Issue)
        @redmine_my_rules_rollup_needed = Services::RollupChange.needed?(self) if is_a?(Issue)
        if is_a?(Issue)
          instance_variable_set(Services::FinancialDelta::IVAR, Services::FinancialDelta.capture(self))
        end
        successful, elapsed = redmine_my_rules_timed { WorkflowRunner.call(self, :before_save) }
        @redmine_my_rules_rollup_needed ||= Services::RollupChange.needed?(self) if is_a?(Issue)
        (@redmine_my_rules_ms ||= { before: 0, after: 0, refresh: 0 })[:before] = elapsed if is_a?(Issue)
        if is_a?(Issue) && (!successful || errors.any?)
          Rails.logger.warn("[redmine_my_rules][callbacks] issue ##{id || 'new'} before_save blocked rules_ran=#{instance_variable_get(:@redmine_my_rules_last_run_count).to_i} errors=#{errors.full_messages.inspect}")
        end
        if is_a?(Issue) && !(successful && errors.empty?)
          Services::PerformanceMonitor.finish_save(self, false)
        end
        throw :abort unless successful && errors.empty?
      end

      def redmine_my_rules_run_after_save
        return if redmine_my_rules_skip_workflows_for_migration?

        remove_instance_variable(Services::TenderFinancialRefresh::RESULT_IVAR) if instance_variable_defined?(Services::TenderFinancialRefresh::RESULT_IVAR)
        log_tender_callback(:after_save)
        successful, elapsed = redmine_my_rules_timed { WorkflowRunner.call(self, :after_save) }
        (@redmine_my_rules_ms ||= { before: 0, after: 0, refresh: 0 })[:after] = elapsed if is_a?(Issue)
        if is_a?(Issue)
          if successful
            result, refresh_ms = redmine_my_rules_timed do
              if Configuration.setting('selective_financial_refresh').to_s == '1' && @redmine_my_rules_rollup_needed == false &&
                 !Services::TenderFinancialRefresh.position_refresh_trigger?(self)
                :unchanged
              else
                Services::TenderFinancialRefresh.call(self)
              end
            end
            if (instance_variable_defined?(:@redmine_cached_budget_used) || instance_variable_get(Services::FinancialDelta::IVAR)) && ![:success, :unchanged].include?(result)
              errors.add(:base, 'تعذر تحديث الرصيد المالي بعد استخدام المخصص المخزن؛ ألغيت العملية لحماية البيانات')
              raise ActiveRecord::RecordInvalid.new(self)
            end
            redmine_rebuild_previous_membership
            @redmine_my_rules_ms[:refresh] = refresh_ms
            log_tender_after_save_summary(result)
          else
            Rails.logger.error("[redmine_my_rules][callbacks] issue ##{id || 'new'} after_save failed rules_ran=#{instance_variable_get(:@redmine_my_rules_last_run_count).to_i}")
            details = errors.full_messages.join(' | ')
            message = "تم حفظ البند ##{id}، لكن فشلت قاعدة بعد الحفظ ولم تكتمل التحديثات المالية. التفاصيل: #{details.presence || 'راجع سجل Redmine وابحث عن [redmine_my_rules].'}"
            instance_variable_set(Services::TenderFinancialRefresh::RESULT_IVAR,
                                  { status: :workflow_failed, message: message,
                                    details: { errors: errors.full_messages } })
          end
        end
        Services::PerformanceMonitor.finish_save(self, successful) if is_a?(Issue)
        throw :abort unless successful
      end

      def redmine_my_rules_timed
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        value = yield
        [value, ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round]
      end

      def redmine_my_rules_skip_workflows_for_migration?
        return true if RedmineMyRules.workflows_suppressed?
        return false unless instance_variable_defined?(:@redmine_my_rules_skip_workflows)

        Rails.logger.debug("[redmine_my_rules][callbacks] skipped_internal_amanat_migration issue_id=#{id.inspect}")
        true
      end

      def log_tender_after_save_summary(result)
        project = self.project
        return unless project

        modules = %w[tenders advances direct_purchase procurement shared_rules].select { |name| project.module_enabled?(name) }
        return if modules.empty?

        Rails.logger.info("[redmine_my_rules] issue ##{id || 'new'} after_save: ran #{instance_variable_get(:@redmine_my_rules_last_run_count).to_i} rule(s) in #{@redmine_my_rules_ms.values.sum}ms (before=#{@redmine_my_rules_ms[:before]} after=#{@redmine_my_rules_ms[:after]} refresh=#{@redmine_my_rules_ms[:refresh]}) financial_refresh=#{result.inspect}")
      end

      def log_tender_callback(event, data = {})
        return unless is_a?(Issue)
        return unless Rails.logger.debug?

        project = self.project
        return unless project

        modules = %w[tenders advances direct_purchase procurement shared_rules].select { |name| project.module_enabled?(name) }
        return if modules.empty?

        selected = ProjectRuleSettings.selected_keys(project_id)
        Rails.logger.debug("[redmine_my_rules][callbacks] version=#{RedmineMyRules::BUILD_VERSION} event=#{event} issue_id=#{id.inspect} project_id=#{project_id.inspect} tracker_id=#{tracker_id} tracker_name=#{tracker&.name.inspect} parent_id=#{parent_id.inspect} status_id=#{status_id} modules=#{modules.inspect} selected_rules=#{selected.inspect} details=#{data.inspect}")
      end
    end
  end
end
