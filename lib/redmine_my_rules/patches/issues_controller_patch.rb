# frozen_string_literal: true

module RedmineMyRules
  module Patches
    module IssuesControllerPatch
      def self.included(base)
        # Outermost: retry. Inside it: READ COMMITTED, so every attempt re-applies it.
        # bulk_update is deliberately NOT retried: Redmine saves each issue in its own
        # transaction, so a deadlock on a later issue would re-run the whole action
        # over issues that already committed and duplicate their notes/journals.
        base.around_action :redmine_my_rules_retry_on_deadlock, only: %i[create update]
        base.around_action :redmine_my_rules_read_committed, only: %i[create update bulk_update]
        base.after_action :redmine_my_rules_show_tender_financial_result, only: %i[create update]
        base.before_action :redmine_my_rules_show_tender_link_diagnostic, only: :show
        Rails.logger.info("[redmine_my_rules][callbacks] attached controller=IssuesController version=#{RedmineMyRules::BUILD_VERSION}")
      end

      private

      # Retries the whole action after a deadlock rollback (opt-in setting).
      def redmine_my_rules_retry_on_deadlock(&block)
        Services::DeadlockRetry.call(context: "#{controller_name}##{action_name}",
                                     before_retry: -> { redmine_my_rules_reset_for_retry },
                                     &block)
      end

      # Applies READ COMMITTED for this request when budget_read_committed is on.
      def redmine_my_rules_read_committed(&block)
        Services::IsolationGuard.call(context: "#{controller_name}##{action_name}", &block)
      end

      # Redmine's before_actions build @issue once; a retry must start from a clean
      # record (fresh attributes, custom values and value_was), not from the object
      # the rolled-back attempt left half-modified. false = do not retry.
      def redmine_my_rules_reset_for_retry
        builder = case action_name
                  when 'update' then :find_issue
                  when 'create' then :build_new_issue_from_params
                  end
        return false unless builder && respond_to?(builder, true)

        send(builder)
        !@issue.nil? && !performed?
      end

      def redmine_my_rules_show_tender_financial_result
        Rails.logger.debug("[redmine_my_rules][callbacks] issue_save_after_action action=#{action_name} issue_id=#{@issue&.id.inspect} project_id=#{@issue&.project_id.inspect} persisted=#{@issue&.persisted?}")
        return unless @issue
        return unless @issue.persisted?

        result = @issue.instance_variable_get(Services::TenderFinancialRefresh::RESULT_IVAR)
        # A workflow can fail after the issue itself was committed. Preserve
        # its actionable flash instead of hiding it behind model errors.
        return if @issue.errors.any? && result.nil?
        unless result
          tracker_ids = Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust) +
                        [Configuration.tender_tracker_id(:company), Configuration.tender_tracker_id(:payment)]
          project_modules = %w[tenders advances direct_purchase shared_rules].select { |name| @issue.project&.module_enabled?(name) }
          if @issue.project&.module_enabled?('tenders') && tracker_ids.include?(@issue.tracker_id.to_i)
            message = 'تم حفظ البند، لكن لم تظهر نتيجة تحديث موقف مالي الإدارة والمخصص السنوي. راجع سجل Redmine وابحث عن [redmine_my_rules].'
            flash[:error] = [flash[:error].presence, message].compact.join(' ')
            Rails.logger.error("[redmine_my_rules][callbacks] missing_financial_result issue_id=#{@issue.id} project_id=#{@issue.project_id} tracker_id=#{@issue.tracker_id} tracker_name=#{@issue.tracker&.name.inspect}")
          elsif @issue.project&.module_enabled?('tenders') && @issue.tracker_id.to_i == Configuration.id(:trackers, :tender_financial_position)
            message = "تم حفظ موقف مالي الإدارة ##{@issue.id}، لكن لم يُحدّث المخصص السنوي من هذا الحفظ. أعد حفظ بند التسديد/الأمانات المرتبط لتشغيل سلسلة التحديث كاملة."
            flash[:error] = [flash[:error].presence, message].compact.join(' ')
          elsif @issue.project&.module_enabled?('tenders') && @issue.tracker_id.to_i == Configuration.id(:trackers, :tender_annual_reserve)
            Rails.logger.debug("[redmine_my_rules][callbacks] reserve_saved issue_id=#{@issue.id} (end of chain, no flash)")
          elsif @issue.project&.module_enabled?('tenders') && Configuration.tender_tracker_ids(:item).include?(@issue.tracker_id.to_i)
            message = "تم حفظ بند العطاء ##{@issue.id}، لكن لم تبدأ إعادة حساب الشركة/التسديد والموقف المالي من هذا البند. تتم السلسلة عند حفظ الشركة أو الدفعة أو بند التسديد/الأمانات."
            flash[:error] = [flash[:error].presence, message].compact.join(' ')
          elsif project_modules.any?
            # Nothing the user needs to read: plain saves stay silent.
            Rails.logger.debug("[redmine_my_rules][callbacks] saved_without_financial_refresh version=#{BUILD_VERSION} issue_id=#{@issue.id} project_id=#{@issue.project_id}")
          else
            Rails.logger.debug("[redmine_my_rules][callbacks] issue_saved issue_id=#{@issue.id} project_id=#{@issue.project_id} tracker_id=#{@issue.tracker_id} financial_refresh=not_applicable")
          end
          return
        end

        flash_key = case result[:status]
                    when :success, :skipped then :notice
                    else :error
                    end
        existing_message = flash[flash_key].presence
        flash[flash_key] = [existing_message, result[:message]].compact.join(' ')
        Rails.logger.debug("[redmine_my_rules][callbacks] flash_shown issue_id=#{@issue.id} status=#{result[:status]} result=#{result.inspect}")
      rescue StandardError => e
        Rails.logger.error("[redmine_my_rules][callbacks] controller_notice_failed issue_id=#{@issue&.id} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).first(8).join(' | ')}")
      end

      def redmine_my_rules_show_tender_link_diagnostic
        return unless request.format.html?
        return unless @issue&.persisted?
        # Preserve the concise success/failure flash created after saving.
        return if flash[:notice].present? || flash[:error].present?

        diagnostic = Services::TenderFinancialRefresh.diagnose(@issue)
        return unless diagnostic

        # A healthy link needs no message on every page view; only problems show.
        return if diagnostic[:status] == :linked

        flash.now[:error] = diagnostic[:message]
        Rails.logger.debug("[redmine_my_rules][callbacks] issue_open_diagnostic_shown issue_id=#{@issue.id} status=#{diagnostic[:status]}")
      rescue StandardError => e
        Rails.logger.error("[redmine_my_rules][callbacks] issue_open_diagnostic_failed issue_id=#{@issue&.id} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).first(8).join(' | ')}")
        flash.now[:error] = 'تعذر فحص ارتباط هذا البند. راجع سجل Redmine وابحث عن [redmine_my_rules][tender_financial].'
      end
    end
  end
end
