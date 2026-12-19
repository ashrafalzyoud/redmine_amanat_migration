# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Recalculates the matching financial position and annual reserve after a
    # settlement/trust item or a supported procurement child is saved.
    class TenderFinancialRefresh
      BUILD_VERSION = '0.14.0.beta49-20261212'
      RESULT_IVAR = :@redmine_my_rules_tender_financial_result
      FIELD_ROLES = %i[observed referral paid unpaid submitted savings].freeze
      SUMMARY_FIELDS = { observed: 456, referral: 458, paid: 459, unpaid: 460, submitted: 488, savings: 465 }.freeze

      # One refresh chain is all-or-nothing: if any step ends in :error, the
      # writes of the earlier steps (item, company, tender, position, reserve)
      # are rolled back to a savepoint, so no half-updated tree is committed.
      # The saved issue itself stays saved; the message tells the user to save again.
      def self.call(issue)
        return run_chain(issue) unless defined?(::ActiveRecord::Rollback) && Issue.respond_to?(:transaction)

        status = nil
        Issue.transaction(requires_new: true) do
          status = run_chain(issue)
          raise ::ActiveRecord::Rollback if status == :error
        end
        mark_rolled_back(issue) if status == :error
        status
      end

      def self.mark_rolled_back(issue)
        result = issue.instance_variable_get(RESULT_IVAR)
        return unless result.is_a?(Hash)

        note = ' تم التراجع عن كل تحديثات هذه السلسلة الجزئية حتى لا تبقى أرقام نصف محدّثة؛ أعد حفظ البند.'
        issue.instance_variable_set(RESULT_IVAR, result.merge(message: "#{result[:message]}#{note}", rolled_back: true))
      end
      private_class_method :mark_rolled_back

      def self.run_chain(issue)
        completed_steps = []
        tender_warning = nil
        return :no_project unless issue.project
        return :not_applicable unless WorkflowRunner.financial_project?(issue.project)
        return refresh_from_position(issue) if position_refresh_trigger?(issue)

        unless supported_tracker?(issue)
          return :tracker_not_configured
        end

        settlement_item = settlement_item_for(issue)
        unless settlement_item
          message = partial_progress_message(completed_steps, 'لم يتم العثور على بند تسديد/أمانات أعلى في تسلسل البند؛ لم يبدأ التحديث المالي للأعلى.')
          set_result(issue, :settlement_item_missing, message)
          log(:error, "settlement_ancestor_missing issue_id=#{issue.id} project_id=#{issue.project_id} tracker_id=#{issue.tracker_id} parent_id=#{issue.parent_id.inspect}")
          return :settlement_item_missing
        end
        completed_steps << "#{source_label(issue)} ##{issue.id} محفوظ"

        tracker = issue.tracker_id.to_i
        family = non_tender_module(issue)
        trust_item = Configuration.tender_tracker_ids(:trust).include?(settlement_item.tracker_id.to_i)
        rule_name = trust_item ? 'مخصص سنوي الامانات' : 'مخصص سنوي للبنود'
        required_rollups = required_rollup_workflows(issue)
        missing_rollups = required_rollups.reject do |workflow_name|
          WorkflowRunner.enabled_for_workflow_name?(workflow_name, issue)
        end
        enabled_rollups = required_rollups - missing_rollups
        if no_required_rollup_enabled?(required_rollups, enabled_rollups)
          message = partial_progress_message(completed_steps, "لم يتم تحديث المجاميع؛ فعّل قاعدة «#{required_rollups.join('، ')}» لهذا المشروع.")
          set_result(issue, :rollup_rule_disabled, message, missing_rollups: missing_rollups)
          log(:warn, "skip issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} reason=no_required_rollup_enabled missing=#{missing_rollups.inspect}")
          return :rollup_rule_disabled
        end
        log(:warn, "partial_rollup_rules issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} enabled=#{enabled_rollups.inspect} missing=#{missing_rollups.inspect}") unless missing_rollups.empty?

        log(:debug, "start source_issue_id=#{issue.id} source_tracker_id=#{issue.tracker_id} settlement_issue_id=#{settlement_item.id} project_id=#{issue.project_id} trust=#{trust_item} rule=#{rule_name.inspect} source_fields=#{source_financial_snapshot(issue).inspect} settlement_fields=#{source_financial_snapshot(settlement_item).inspect}")
        if !family && tracker == Configuration.tender_tracker_id(:company)
          referral_result = refresh_company_referral(issue, settlement_item)
          log(:debug, "company_referral_rollup source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} result=#{referral_result.inspect}")
          if referral_result[:status] == :not_direct_child
            message = partial_progress_message(completed_steps, "تعذر تحديث الإحالة؛ يجب أن تكون الشركة ##{issue.id} ابناً مباشراً لبند التسديد/الأمانات ##{settlement_item.id}.")
            set_result(issue, :company_not_direct_child, message, referral_result)
            log(:error, "company_hierarchy_invalid source_issue_id=#{issue.id} details=#{referral_result.inspect}")
            return :company_not_direct_child
          end
          completed_steps << "بند التسديد/الأمانات ##{settlement_item.id} (الإحالة والوفر) تم تحديثهما والتحقق منهما"
        elsif !family && tracker == Configuration.tender_tracker_id(:payment)
          paid_workflow = 'طريقة احتساب مسدد العطاءات'
          payment_rollup_result = refresh_payment_totals(
            issue,
            settlement_item,
            include_paid: paid_status_involved?(issue) &&
                          WorkflowRunner.enabled_for_workflow_name?(paid_workflow, issue),
            include_submitted: WorkflowRunner.enabled_for_workflow_name?('طريقة مرفوع تسديد عطاءات', issue)
          )
          log(:debug, "payment_amount_rollup source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} result=#{payment_rollup_result.inspect}")
          if payment_rollup_result[:status] == :invalid_hierarchy
            message = partial_progress_message(completed_steps, "لم يتم تحديث مبالغ الشركة والبند؛ يجب أن تكون الدفعة ##{issue.id} تحت الشركة، والشركة تحت بند التسديد/الأمانات ##{settlement_item.id}.")
            set_result(issue, :payment_hierarchy_invalid, message, payment_rollup_result)
            log(:error, "payment_hierarchy_invalid source_issue_id=#{issue.id} details=#{payment_rollup_result.inspect}")
            return :payment_hierarchy_invalid
          end
          if payment_rollup_result[:company_id]
            fields = []
            fields << 'المسدد' if payment_rollup_result[:paid_enabled]
            fields << 'المرفوع للتسديد' if payment_rollup_result[:submitted_enabled]
            completed_steps << "الشركة ##{payment_rollup_result[:company_id]} (#{fields.join(' و')}) تم تحديثها والتحقق منها"
            completed_steps << "بند التسديد/الأمانات ##{payment_rollup_result[:settlement_id]} (#{fields.join(' و')}) تم تحديثه والتحقق منه"
          end
        end

        selective_roles = !family && tracker == Configuration.tender_tracker_id(:payment) && issue.instance_variable_get(Services::FinancialDelta::IVAR) && missing_rollups.empty? ? Services::FinancialDelta::PAYMENT_ROLES : nil
        tender_rollup_result = if tender_rollup_applicable?(settlement_item, require_parent: !family.nil?)
                                 Rules::Rollups::FinancialRollups.refresh_tender_observed_for_issue(settlement_item, roles: selective_roles)
                               else
                                 { status: :not_applicable }
                               end
        # Cheap tripwire: a payment-only change must never touch observed/referral/savings.
        log(:debug, "tender_rollup_roles source_issue_id=#{issue.id} roles=#{tender_rollup_result[:roles].inspect}")
        log(:debug, "tender_rollup source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} result=#{tender_rollup_result.inspect}")
        if tender_rollup_result[:status] == :updated
          completed_steps << "العطاء ##{tender_rollup_result[:parent_id]} (الحقول المالية الستة) تم تحديثه والتحقق منه"
        elsif tender_rollup_result[:status] == :no_parent
          tender_warning = "لا يوجد عطاء أب لبند التسديد/الأمانات ##{settlement_item.id}؛ لم تتحدث مجاميع العطاء."
          log(:error, "tender_parent_missing source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id}")
        end

        unless WorkflowRunner.enabled_for_workflow_name?(rule_name, issue)
          message = partial_progress_message(completed_steps, 'لم يتم تحديث موقف مالي الإدارة أو المخصص السنوي؛ قاعدة المخصص السنوي غير مفعّلة لهذا المشروع.')
          set_result(issue, :rule_disabled, message, settlement_issue_id: settlement_item.id, rule: rule_name)
          log(:warn, "skip_financial_positions source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} reason=annual_rule_disabled rule=#{rule_name.inspect}")
          return :rule_disabled
        end

        criteria = position_match_criteria(settlement_item, trust_item)
        log(:debug, "position_match_start source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} project_id=#{issue.project_id} tracker_id=#{Configuration.id(:trackers, :tender_financial_position)} criteria=#{criteria.inspect}")
        position = matching_position(settlement_item, trust_item)
        unless position
          message = partial_progress_message(completed_steps, 'لم يتم العثور على موقف مالي الإدارة المطابق؛ لم يتم تحديث الموقف أو المخصص السنوي.')
          set_result(issue, :position_missing, message)
          log(:error, "position_not_found source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} criteria=#{criteria.inspect} candidates=#{Issue.where(project_id: issue.project_id, tracker_id: Configuration.id(:trackers, :tender_financial_position)).count}")
          return :position_missing
        end

        link_state = ensure_related_issue_link(settlement_item, position)
        log(:debug, "related_issue_link source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} position_id=#{position.id} state=#{link_state}")
        completed_steps << "علاقة «مرتبط بـ» بين بند ##{settlement_item.id} وموقف ##{position.id} #{link_state == :created ? 'أُنشئت' : 'موجودة'} وتم التحقق منها" if link_state != :failed

        BudgetBalance.lock_chain(position, matching_reserve(position, trust_item)) if Configuration.setting('budget_position_lock').to_s == '1'
        position_before = financial_snapshot(position)
        delta_reserve = matching_reserve(position, trust_item) if issue.instance_variable_get(Services::FinancialDelta::IVAR)
        delta_applied = delta_reserve && FinancialDelta.apply(issue, position, delta_reserve)
        FinancialPositionCalculator.call(position, 'حساب الموقف المالي جديد 1', persist: true) unless delta_applied
        position.update_column(:updated_on, Time.current)
        position_summary = financial_snapshot(position)
        verify_summary_snapshot!(position.id, position_summary)
        completed_steps << "موقف مالي الإدارة ##{position.id} (184) تم تحديثه والتحقق من حقوله الستة"
        log(:debug, "position_184_recalculated source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} position_id=#{position.id} summary_before=#{position_before.inspect} summary_after=#{position_summary.inspect} source_fields=#{source_financial_snapshot(position).inspect}")

        reserve_tracker_id = Configuration.id(:trackers, :tender_annual_reserve)
        previous_reserve = position.parent if position.parent&.tracker_id == reserve_tracker_id
        reserve = matching_reserve(position, trust_item)
        unless reserve
          message = partial_progress_message(completed_steps, "لم يتم العثور على المخصص السنوي المطابق لموقف ##{position.id}؛ لم يتم تحديث المخصص.")
          set_result(issue, :reserve_missing, message, position_id: position.id)
          log(:error, "reserve_not_found source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} position_id=#{position.id} trust=#{trust_item} criteria=#{reserve_match_criteria(position, trust_item).inspect}")
          return :reserve_missing
        end

        if position.parent_id != reserve.id
          old_parent_id = position.parent_id
          RedmineMyRules.with_workflows_suppressed do
            position.parent_issue_id = reserve.id
            position.save!
          end
          log(:debug, "position_parent_link position_id=#{position.id} old_parent_id=#{old_parent_id.inspect} reserve_id=#{reserve.id}")
        else
          log(:debug, "position_parent_link position_id=#{position.id} reserve_id=#{reserve.id} state=already_linked")
        end
        unless position.reload.parent_id == reserve.id
          message = partial_progress_message(completed_steps, "لم يثبت ربط موقف ##{position.id} بالمخصص السنوي ##{reserve.id}.")
          set_result(issue, :reserve_link_failed, message, position_id: position.id, reserve_id: reserve.id)
          return :reserve_link_failed
        end

        reserve_before = financial_snapshot(reserve)
        FinancialPositionCalculator.call(reserve, 'حساب المخصص السنوي الاجمالي', persist: true) unless delta_applied && delta_reserve.id == reserve.id
        reserve.update_column(:updated_on, Time.current)
        reserve_summary = financial_snapshot(reserve)
        verify_summary_snapshot!(reserve.id, reserve_summary)
        completed_steps << "المخصص السنوي ##{reserve.id} (212) تم تحديثه والتحقق من حقوله الستة"
        log(:debug, "reserve_212_recalculated source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} position_id=#{position.id} reserve_id=#{reserve.id} summary_before=#{reserve_before.inspect} summary_after=#{reserve_summary.inspect}")

        if previous_reserve && previous_reserve.id != reserve.id
          previous_before = financial_snapshot(previous_reserve)
          FinancialPositionCalculator.call(previous_reserve, 'حساب المخصص السنوي الاجمالي', persist: true)
          previous_reserve.update_column(:updated_on, Time.current)
          log(:debug, "previous_reserve_recalculated source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} position_id=#{position.id} reserve_id=#{previous_reserve.id} summary_before=#{previous_before.inspect} summary_after=#{financial_snapshot(previous_reserve).inspect}")
        end

        if link_state == :failed
          status = :relation_failed
          message = partial_progress_message(completed_steps, "تعذر إنشاء علاقة «مرتبط بـ» بين بند التسديد/الأمانات ##{settlement_item.id} وموقف ##{position.id}.")
        elsif tender_warning
          status = :partial_success
          message = partial_progress_message(completed_steps, tender_warning)
        elsif missing_rollups.any?
          status = :partial_success
          message = partial_progress_message(completed_steps, "اكتمل الجزء الممكن، لكن القواعد التالية غير مفعّلة وقد تبقى حقولها دون تحديث: #{missing_rollups.join('، ')}.")
        else
          status = :success
          tender_id = tender_rollup_result[:status] == :updated ? tender_rollup_result[:parent_id] : nil
          message = short_success_message(issue, settlement_item, tender_id, position, reserve)
          log(:debug, "success_detail steps=#{completed_steps.inspect} position=#{summary_text(position_summary)} reserve=#{summary_text(reserve_summary)}")
        end
        set_result(issue, status, message, position_id: position.id, reserve_id: reserve.id, relation: link_state,
                   completed_steps: completed_steps, position_summary: position_summary, reserve_summary: reserve_summary,
                   tender_rollup: tender_rollup_result, payment_rollup: payment_rollup_result, company_rollup: referral_result)
        log(:debug, "complete source_issue_id=#{issue.id} settlement_issue_id=#{settlement_item.id} position_id=#{position.id} reserve_id=#{reserve.id} relation=#{link_state}")
        status
      rescue StandardError => e
        # A deadlock already rolled the transaction back: continuing would save a
        # half-updated tree. Let the outer retry (or the error page) handle it.
        raise if Services::DeadlockRetry.deadlock?(e)

        message = partial_progress_message(completed_steps || [], "توقف التحديث بسبب خطأ #{e.class}: #{e.message}")
        set_result(issue, :error, message, completed_steps: completed_steps || [], exception: e.class.name, error: e.message)
        log(:error, "exception issue_id=#{issue&.id} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).join(' | ')}")
        :error
      end

      POSITION_MODULES = %w[tenders advances direct_purchase].freeze

      # Saving the financial position (tracker 184) itself, in a tenders,
      # advances or direct-purchase project.
      def self.position_refresh_trigger?(issue)
        return false unless issue&.project
        return false unless issue.tracker_id.to_i == Configuration.id(:trackers, :tender_financial_position)

        POSITION_MODULES.any? { |name| issue.project.module_enabled?(name) }
      end

      # Saving a position recalculates its six totals from the stored values of
      # its settlement/trust items, then the annual reserve above it. The items
      # are summed as stored (they refresh when their own issue is saved); the
      # message says how many were summed instead of claiming a rebuild.
      def self.refresh_from_position(saved_position)
        completed_steps = []
        position = Issue.find(saved_position.id)
        trust_item = Configuration.tender_tracker_ids(:trust).include?(position.custom_field_value(448).to_i)
        rule_name = trust_item ? 'مخصص سنوي الامانات' : 'مخصص سنوي للبنود'
        item_count = position_item_count(position, trust_item)
        completed_steps << "موقف مالي الإدارة ##{position.id} محفوظ"

        unless WorkflowRunner.enabled_for_workflow_name?(rule_name, position)
          message = partial_progress_message(completed_steps, 'لم يتم تحديث المخصص السنوي؛ قاعدة المخصص السنوي غير مفعّلة لهذا المشروع.')
          set_result(saved_position, :rule_disabled, message, rule: rule_name)
          return :rule_disabled
        end

        reserve = matching_reserve(position, trust_item)
        unless reserve
          message = partial_progress_message(completed_steps, "لم يتم العثور على المخصص السنوي المطابق لموقف ##{position.id}؛ لم يتم تحديث المخصص.")
          set_result(saved_position, :reserve_missing, message, position_id: position.id)
          log(:error, "position_save_reserve_not_found position_id=#{position.id} trust=#{trust_item} criteria=#{reserve_match_criteria(position, trust_item).inspect}")
          return :reserve_missing
        end

        previous_reserve = position.parent if position.parent&.tracker_id == reserve.tracker_id && position.parent_id != reserve.id
        BudgetBalance.lock_chain(position, reserve)
        FinancialPositionCalculator.call(position, 'حساب الموقف المالي جديد 1', persist: true)
        position.update_column(:updated_on, Time.current)
        position_summary = financial_snapshot(position)
        verify_summary_snapshot!(position.id, position_summary)
        completed_steps << "موقف مالي الإدارة ##{position.id} تم تحديثه من #{item_count} بند تسديد/أمانات مرتبط"

        if position.parent_id != reserve.id
          RedmineMyRules.with_workflows_suppressed do
            position.parent_issue_id = reserve.id
            position.save!
          end
          unless position.reload.parent_id == reserve.id
            message = partial_progress_message(completed_steps, "لم يثبت ربط موقف ##{position.id} بالمخصص السنوي ##{reserve.id}.")
            set_result(saved_position, :reserve_link_failed, message, position_id: position.id, reserve_id: reserve.id)
            return :reserve_link_failed
          end
        end

        FinancialPositionCalculator.call(reserve, 'حساب المخصص السنوي الاجمالي', persist: true)
        reserve.update_column(:updated_on, Time.current)
        reserve_summary = financial_snapshot(reserve)
        verify_summary_snapshot!(reserve.id, reserve_summary)
        completed_steps << "المخصص السنوي ##{reserve.id} تم تحديثه والتحقق منه"

        if previous_reserve
          FinancialPositionCalculator.call(previous_reserve, 'حساب المخصص السنوي الاجمالي', persist: true)
          previous_reserve.update_column(:updated_on, Time.current)
        end

        message = "تم التحديث: موقف مالي الإدارة #{issue_link(position.id, position.subject)} " \
                  "(جُمعت قيم #{item_count} بند تسديد/أمانات مرتبط كما هي محفوظة) ← " \
                  "المخصص السنوي #{issue_link(reserve.id, reserve.subject)}"
        set_result(saved_position, :success, message, position_id: position.id, reserve_id: reserve.id,
                   item_count: item_count, completed_steps: completed_steps,
                   position_summary: position_summary, reserve_summary: reserve_summary)
        log(:debug, "position_save_complete position_id=#{position.id} reserve_id=#{reserve.id} items=#{item_count}")
        :success
      rescue StandardError => e
        raise if Services::DeadlockRetry.deadlock?(e)

        message = partial_progress_message(completed_steps || [], "توقف التحديث بسبب خطأ #{e.class}: #{e.message}")
        set_result(saved_position, :error, message, completed_steps: completed_steps || [], exception: e.class.name, error: e.message)
        log(:error, "position_save_exception position_id=#{saved_position&.id} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).join(' | ')}")
        :error
      end

      # Same item scope the position calculation sums.
      def self.position_item_count(position, trust_item)
        position_item_scope(position, trust_item).distinct.count('issues.id')
      end

      # The items a position sums (same scope the calculator uses).
      def self.position_item_scope(position, trust_item)
        type = position.custom_field_value(448).to_i
        if trust_item
          Issue.joins(:custom_values).where(project_id: position.project_id, tracker_id: type,
                                           custom_values: { custom_field_id: 541, value: position.custom_field_value(541).to_i.to_s })
        else
          Issue.where(project_id: position.project_id, tracker_id: type)
        end
      end
      private_class_method :position_item_count

      # Public resolver used by migration reversal while the copied settlement
      # item still exists. The business-tree parent is the tender; this lookup
      # resolves Tracker 184 using the same configured key as the normal refresh.
      # Capture the previous membership before changing or deleting a financial issue.
      def self.previous_membership(issue)
        return unless issue.persisted? && WorkflowRunner.financial_project?(issue.project)
        # A deleted or moved financial position leaves its old annual reserve stale.
        return position_membership(issue) if issue.tracker_id.to_i == Configuration.id(:trackers, :tender_financial_position)
        # Advance and direct-purchase children are rebuilt with their own formulas.
        family = non_tender_module(issue)
        return family_membership(issue, family) if family
        return unless refresh_trigger_tracker_ids.include?(issue.tracker_id.to_i)
        return unless supported_tracker?(issue)
        item = settlement_item_for(issue)
        return unless item
        position = financial_position_for(item)
        { tracker: issue.tracker_id, parent: issue.parent_id, item: item.id,
          tender: tender_rollup_applicable?(item) ? item.parent_id : nil,
          position: position&.id, reserve: position&.parent_id }
      end

      # { kind: :position, reserve: id } for a position that is deleted or moved.
      def self.position_membership(issue)
        reserve = issue.parent
        return unless reserve && reserve.tracker_id.to_i == Configuration.id(:trackers, :tender_annual_reserve)

        { kind: :position, reserve: reserve.id }
      end
      private_class_method :position_membership

      # { kind: :family, ... } for an advance, receipt or direct-purchase payment
      # that is deleted or moved: its settlement item is rebuilt afterwards.
      def self.family_membership(issue, family)
        return unless supported_tracker?(issue)

        item = settlement_item_for(issue)
        return unless item

        position = financial_position_for(item)
        { kind: :family, family: family, tracker: issue.tracker_id, item: item.id,
          position: position&.id, reserve: position&.parent_id }
      end
      private_class_method :family_membership

      # Reserve (and position) recalculation shared by the old-branch rebuilds.
      def self.recalculate_position_and_reserve(context)
        position = Issue.find_by(id: context[:position], tracker_id: Configuration.id(:trackers, :tender_financial_position)) if context[:position]
        reserve = Issue.find_by(id: context[:reserve], tracker_id: Configuration.id(:trackers, :tender_annual_reserve)) if context[:reserve]
        FinancialPositionCalculator.call(position, 'حساب الموقف المالي جديد 1', persist: true) if position
        FinancialPositionCalculator.call(reserve, 'حساب المخصص السنوي الاجمالي', persist: true) if reserve
      end
      private_class_method :recalculate_position_and_reserve

      # Rebuild the old branch bottom-up, including empty child collections.
      # Called inside the issue transaction; a failed write aborts the change.
      def self.rebuild_previous_membership(context)
        return unless context

        case context[:kind]
        when :position
          return recalculate_position_and_reserve(context)
        when :family
          item = Issue.find_by(id: context[:item])
          ItemRebuild.rebuild_family_values(item, context.fetch(:family)) if item
          return recalculate_position_and_reserve(context)
        end
        tracker = context.fetch(:tracker).to_i
        company = Issue.find_by(id: context[:parent]) if tracker == Configuration.tender_tracker_id(:payment)
        item = Issue.find_by(id: context[:item])
        paid = Configuration.tender_field_id(:paid)
        referral = Configuration.tender_field_id(:referral)
        unpaid = Configuration.tender_field_id(:unpaid)
        submitted = Configuration.tender_field_id(:submitted)
        observed = Configuration.tender_field_id(:observed)
        savings = Configuration.tender_field_id(:savings)
        if company && company.tracker_id.to_i == Configuration.tender_tracker_id(:company)
          scope = Issue.where(parent_id: company.id, tracker_id: Configuration.tender_tracker_id(:payment))
          total_paid = CustomValueSum.call(scope: scope.where(status_id: Configuration.id(:statuses, :paid)), field_id: paid)
          total_submitted = CustomValueSum.call(scope: scope, field_id: submitted)
          own_referral = FinancialMath.decimal(company.custom_field_value(referral))
          persist_issue_values(company.id, paid => total_paid.to_s('F'), submitted => total_submitted.to_s('F'),
                               unpaid => (own_referral - total_paid).round(3).to_s('F'))
        end
        item_trackers = Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)
        if item && item_trackers.include?(item.tracker_id.to_i) && tracker != item.tracker_id.to_i
          scope = Issue.where(parent_id: item.id, tracker_id: Configuration.tender_tracker_id(:company))
          totals = CustomValueSum.call_many(scope: scope, field_ids: [paid, referral, submitted])
          own_observed = FinancialMath.decimal(item.custom_field_value(observed))
          totals[unpaid] = totals.fetch(referral) - totals.fetch(paid)
          totals[savings] = totals.fetch(referral).zero? ? BigDecimal('0') : own_observed - totals.fetch(referral)
          persist_issue_values(item.id, totals.transform_values { |v| v.round(3).to_s('F') })
        end
        tender = Issue.find_by(id: context[:tender]) if context[:tender]
        if tender
          scope = Issue.where(parent_id: tender.id, tracker_id: item_trackers)
          totals = CustomValueSum.call_many(scope: scope, field_ids: [observed, referral, paid, unpaid, submitted])
          totals[savings] = totals.fetch(referral).zero? ? BigDecimal('0') : totals.fetch(observed) - totals.fetch(referral)
          persist_issue_values(tender.id, totals.transform_values { |v| v.round(3).to_s('F') })
        end
        recalculate_position_and_reserve(context)
      end

      def self.financial_position_for(issue)
        return unless issue && issue.project
        return unless refresh_trigger_tracker_ids.include?(issue.tracker_id.to_i)

        trust_item = Configuration.tender_tracker_ids(:trust).include?(issue.tracker_id.to_i)
        matching_position(issue, trust_item)
      end

      # Read-only diagnosis shown when a user opens an existing settlement/trust
      # issue. This reports the current links without creating or changing them.
      def self.diagnose(issue)
        return unless WorkflowRunner.financial_project?(issue.project)

        trust_item = Configuration.tender_tracker_ids(:trust).include?(issue.tracker_id.to_i)
        role = trust_item ? :trust : :settlement
        return unless Configuration.tender_tracker_ids(role).include?(issue.tracker_id.to_i)

        rule_name = trust_item ? 'مخصص سنوي الامانات' : 'مخصص سنوي للبنود'
        unless WorkflowRunner.enabled_for_workflow_name?(rule_name, issue)
          return diagnosis(:rule_disabled, 'قاعدة تحديث المخصص السنوي غير مفعّلة؛ لم يتم تحديث موقف مالي الإدارة أو المخصص السنوي.', issue_id: issue.id, rule: rule_name)
        end

        criteria = position_match_criteria(issue, trust_item)
        position = matching_position(issue, trust_item)
        unless position
          return diagnosis(:position_missing, 'لم يتم العثور على موقف مالي الإدارة المطابق لهذا البند.',
                           issue_id: issue.id, criteria: criteria)
        end

        relation_exists = related_issue_link_exists?(issue, position)
        reserve_criteria = reserve_match_criteria(position, trust_item)
        reserve = matching_reserve(position, trust_item)
        summary = financial_snapshot(position)

        unless reserve
          message = "تم العثور على موقف مالي الإدارة ##{position.id}، لكن لم يتم العثور على المخصص السنوي المطابق."
          return diagnosis(:reserve_missing, message, issue_id: issue.id, position_id: position.id,
                           relation_exists: relation_exists, reserve_criteria: reserve_criteria,
                           position_summary: summary)
        end

        unless relation_exists && position.parent_id == reserve.id
          problems = []
          problems << 'علاقة البند بموقف مالي الإدارة غير موجودة' unless relation_exists
          problems << 'موقف مالي الإدارة ليس تابعاً للمخصص السنوي المحدد' unless position.parent_id == reserve.id
          message = "تم العثور على موقف مالي الإدارة ##{position.id} والمخصص السنوي ##{reserve.id}، لكن #{problems.join('، ')}. احفظ البند لإعادة المحاولة."
          return diagnosis(:links_incomplete, message, issue_id: issue.id, position_id: position.id,
                           reserve_id: reserve.id, relation_exists: relation_exists,
                           parent_id: position.parent_id, position_summary: summary)
        end

        message = "الربط المالي مكتمل: موقف مالي الإدارة ##{position.id} والمخصص السنوي ##{reserve.id}."
        diagnosis(:linked, message, issue_id: issue.id, position_id: position.id, reserve_id: reserve.id,
                  relation_exists: relation_exists, position_summary: summary)
      rescue StandardError => e
        message = 'تعذر فحص حالة الموقف المالي. راجع سجل Redmine أو أرسل رقم البند للدعم.'
        diagnosis(:diagnostic_error, message, issue_id: issue&.id, exception: e.class.name, error: e.message)
      end

      def self.diagnosis(status, message, details = {})
        result = { status: status, message: message }.merge(details)
        log(:debug, "open_issue_diagnostic version=#{BUILD_VERSION} status=#{status} details=#{result.except(:message).inspect}")
        result
      end
      private_class_method :diagnosis

      def self.refresh_trigger_tracker_ids
        (Configuration.tender_tracker_ids(:settlement) +
          Configuration.tender_tracker_ids(:trust) +
          [Configuration.tender_tracker_id(:company), Configuration.tender_tracker_id(:payment)]).map(&:to_i).uniq
      end
      private_class_method :refresh_trigger_tracker_ids

      # The paid total must be rebuilt when the payment is paid now OR was paid
      # before this save (entering, leaving, or being cancelled from "paid").
      def self.paid_status_involved?(issue)
        return true if issue.instance_variable_get(:@redmine_my_rules_force_paid)

        paid_status = Configuration.id(:statuses, :paid)
        previous = issue.respond_to?(:status_id_before_last_save) ? issue.status_id_before_last_save.to_i : 0
        [issue.status_id.to_i, previous].include?(paid_status)
      end

      def self.refresh_trigger?(issue)
        WorkflowRunner.financial_project?(issue.project) && supported_tracker?(issue)
      end

      def self.supported_tracker?(issue)
        tracker = issue.tracker_id.to_i
        family = non_tender_module(issue)
        return issue.project.module_enabled?(family) if family

        if tender_child_tracker?(tracker)
          return issue.project.module_enabled?('tenders')
        end

        refresh_trigger_tracker_ids.include?(tracker)
      end
      private_class_method :supported_tracker?

      def self.tender_rollup_applicable?(settlement_item, require_parent: false)
        return false unless settlement_item.project.module_enabled?('tenders')
        return !require_parent unless settlement_item.parent_id

        Configuration.tender_tracker_ids(:item).include?(settlement_item.parent&.tracker_id.to_i)
      end
      private_class_method :tender_rollup_applicable?

      def self.non_tender_module(issue)
        tracker = issue.tracker_id.to_i
        return if tender_child_tracker?(tracker) && issue.project&.module_enabled?('tenders')

        advance_trackers = %i[advance_work_item advance_company advance_receipt].map { |key| Configuration.id(:trackers, key) }
        return 'advances' if advance_trackers.include?(tracker)
        return 'direct_purchase' if tracker == Configuration.id(:trackers, :direct_purchase)
      end
      private_class_method :non_tender_module

      def self.tender_child_tracker?(tracker)
        [Configuration.tender_tracker_id(:company), Configuration.tender_tracker_id(:payment)].include?(tracker)
      end
      private_class_method :tender_child_tracker?

      # Resolve a saved procurement child to its enclosing settlement or trust
      # item. The financial position belongs to that item, not to each leaf.
      def self.settlement_item_for(issue)
        settlement_tracker_ids = Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)
        tracker = issue.tracker_id.to_i
        if non_tender_module(issue) && !settlement_tracker_ids.include?(tracker)
          # Receipt rollups span receipt → advance → settlement. The other
          # advance and direct-purchase rollups reach one parent.
          levels = tracker == Configuration.id(:trackers, :advance_receipt) ? 2 : 1
          settlement = issue
          levels.times do
            settlement = settlement.parent
            return unless settlement && settlement.project_id == issue.project_id
          end
          return settlement if settlement_tracker_ids.include?(settlement.tracker_id.to_i)

          return
        end

        current = issue
        16.times do
          return current if settlement_tracker_ids.include?(current.tracker_id.to_i)

          current = current.parent
          break unless current
        end
        nil
      end
      private_class_method :settlement_item_for

      def self.required_rollup_workflows(issue)
        return Rules::Rollups::FinancialRollups.applicable_family_workflows(issue) if non_tender_module(issue)

        tracker = issue.tracker_id.to_i
        if tracker == Configuration.tender_tracker_id(:company)
          ['طريقة احتساب احالة العطاء']
        elsif tracker == Configuration.tender_tracker_id(:payment)
          workflows = ['طريقة مرفوع تسديد عطاءات']
          workflows << 'طريقة احتساب مسدد العطاءات' if paid_status_involved?(issue)
          workflows
        else
          []
        end
      end
      private_class_method :required_rollup_workflows

      def self.no_required_rollup_enabled?(required, enabled)
        required.any? && enabled.empty?
      end
      private_class_method :no_required_rollup_enabled?

      # Rebuild payment totals from direct payment children up through their
      # company and settlement/trust parent before refreshing the tender.
      def self.refresh_payment_totals(payment, settlement_item, include_paid:, include_submitted:)
        company = payment.parent
        expected_company_tracker = Configuration.tender_tracker_id(:company)
        payment_tracker = Configuration.tender_tracker_id(:payment)
        unless company && company.tracker_id.to_i == expected_company_tracker &&
               company.parent_id.to_i == settlement_item.id.to_i
          return { status: :invalid_hierarchy, payment_id: payment.id,
                   company_id: company&.id, company_tracker_id: company&.tracker_id,
                   settlement_id: settlement_item.id, company_parent_id: company&.parent_id }
        end

        paid_field = Configuration.tender_field_id(:paid)
        unpaid_field = Configuration.tender_field_id(:unpaid)
        referral_field = Configuration.tender_field_id(:referral)
        submitted_field = Configuration.tender_field_id(:submitted)
        paid_status = Configuration.id(:statuses, :paid)
        payment_scope = Issue.where(parent_id: company.id, tracker_id: payment_tracker)
        paid_scope = payment_scope.where(status_id: paid_status)
        payment_values = []
        if Rails.logger.debug?
          payment_values = CustomValue.where(customized_type: 'Issue', customized_id: payment_scope.reselect('issues.id'),
                                             custom_field_id: [paid_field, submitted_field]).pluck(:customized_id, :custom_field_id, :value)
        end
        company_updates = {}
        if include_submitted
          submitted_total = Services::CustomValueSum.call(scope: payment_scope, field_id: submitted_field).round(3)
          company_updates[submitted_field] = submitted_total
        end

        if include_paid
          company_paid = Services::CustomValueSum.call(scope: paid_scope, field_id: paid_field).round(3)
          company_referral = stored_field_value(company, referral_field)
          company_updates[paid_field] = company_paid
          company_updates[unpaid_field] = (company_referral - company_paid).round(3)
        end
        persist_issue_values(company.id, company_updates)

        company_scope = Issue.where(parent_id: settlement_item.id, tracker_id: expected_company_tracker)
        company_totals = Services::CustomValueSum.call_many(scope: company_scope,
                                                             field_ids: [paid_field, submitted_field])
        settlement_updates = {}
        if include_submitted
          settlement_updates[submitted_field] = company_totals[submitted_field].round(3)
        end
        if include_paid
          settlement_paid = company_totals[paid_field].round(3)
          settlement_referral = stored_field_value(settlement_item, referral_field)
          settlement_updates[paid_field] = settlement_paid
          settlement_updates[unpaid_field] = (settlement_referral - settlement_paid).round(3)
        end
        persist_issue_values(settlement_item.id, settlement_updates)

        {
          status: :updated,
          payment_id: payment.id,
          company_id: company.id,
          settlement_id: settlement_item.id,
          paid_enabled: include_paid,
          submitted_enabled: include_submitted,
          paid_status_id: paid_status,
          payment_values: payment_values,
          company_totals: company_updates,
          settlement_totals: settlement_updates
        }
      end
      private_class_method :refresh_payment_totals

      def self.stored_field_value(issue, field_id)
        FinancialMath.decimal(CustomValue.where(customized_type: 'Issue', customized_id: issue.id,
                                                custom_field_id: field_id).pick(:value))
      end
      private_class_method :stored_field_value

      def self.persist_issue_values(issue_id, updates)
        CustomValue.transaction do
          updates.each do |field_id, value|
            custom_value = CustomValue.find_or_initialize_by(customized_type: 'Issue',
                                                              customized_id: issue_id,
                                                              custom_field_id: field_id)
            next if !custom_value.new_record? && FinancialMath.same_numeric_value?(custom_value.value, value)

            # Always store a plain decimal string, never BigDecimal's scientific form.
            custom_value.value = FinancialMath.stored_value(value)
            custom_value.save!(validate: false)
          end
        end
        verify_issue_values!(issue_id, updates)
      end
      private_class_method :persist_issue_values

      def self.verify_issue_values!(issue_id, expected_values)
        stored = CustomValue.where(customized_type: 'Issue', customized_id: issue_id,
                                   custom_field_id: expected_values.keys).pluck(:custom_field_id, :value).to_h
        mismatches = expected_values.each_with_object({}) do |(field_id, expected), result|
          actual = stored[field_id]
          result[field_id] = { expected: expected, actual: actual } unless FinancialMath.same_numeric_value?(actual, expected)
        end
        return true if mismatches.empty?

        raise "Tender update verification failed for issue ##{issue_id}: #{mismatches.inspect}"
      end
      private_class_method :verify_issue_values!

      def self.verify_summary_snapshot!(issue_id, snapshot)
        raise "Financial summary snapshot failed for issue ##{issue_id}: #{snapshot.inspect}" if snapshot.key?(:snapshot_error)

        expected_roles = %w[observed referral paid unpaid submitted savings]
        missing = expected_roles.reject { |role| snapshot.key?("#{role}(#{SUMMARY_FIELDS.fetch(role.to_sym)})") }
        raise "Financial summary is incomplete for issue ##{issue_id}: #{missing.inspect}" unless missing.empty?

        true
      end
      private_class_method :verify_summary_snapshot!

      # Link to an issue for flash messages. Redmine renders flash values as
      # HTML, so every user-controlled string is escaped here.
      def self.issue_link(id, subject = nil)
        root = defined?(Redmine::Utils) ? Redmine::Utils.relative_url_root.to_s : ''
        title = subject.to_s.empty? ? '' : %( title="#{ERB::Util.html_escape(subject)}")
        %(<a href="#{root}/issues/#{id.to_i}"#{title}>##{id.to_i}</a>)
      end

      def self.short_success_message(issue, settlement_item, tender_id, position, reserve)
        parts = ["#{source_label(issue)} #{issue_link(issue.id, issue.subject)} #{ERB::Util.html_escape(issue.subject)}".strip]
        parts << "بند التسديد/الأمانات #{issue_link(settlement_item.id, settlement_item.subject)}" unless settlement_item.id == issue.id
        if tender_id
          tender_subject = Issue.where(id: tender_id).pick(:subject)
          parts << "العطاء #{issue_link(tender_id, tender_subject)}"
        end
        parts << "موقف مالي الإدارة #{issue_link(position.id, position.subject)}"
        parts << "المخصص السنوي #{issue_link(reserve.id, reserve.subject)}"
        "تم التحديث: #{parts.join(' ← ')}"
      end
      private_class_method :issue_link, :short_success_message

      def self.summary_text(snapshot)
        [[:observed, 'المرصود'], [:referral, 'الإحالة'], [:paid, 'المسدد'],
         [:unpaid, 'غير المسدد'], [:submitted, 'المرفوع للتسديد'], [:savings, 'الوفر']]
          .map { |role, label| "#{label}=#{snapshot["#{role}(#{SUMMARY_FIELDS.fetch(role)})"]}" }.join('، ')
      end
      private_class_method :summary_text

      def self.source_label(issue)
        family = non_tender_module(issue)
        if family == 'advances'
          'بند السلفة'
        elsif family == 'direct_purchase'
          'بند الشراء المباشر'
        elsif issue.tracker_id.to_i == Configuration.tender_tracker_id(:payment)
          'الدفعة'
        elsif issue.tracker_id.to_i == Configuration.tender_tracker_id(:company)
          'الشركة'
        elsif Configuration.tender_tracker_ids(:trust).include?(issue.tracker_id.to_i)
          'بند الأمانات'
        else
          'بند التسديد'
        end
      end
      private_class_method :source_label

      def self.partial_progress_message(completed_steps, reason)
        prefix = completed_steps.empty? ? 'لم تكتمل سلسلة التحديث' : "اكتمل حتى الآن: #{completed_steps.join(' ← ')}"
        "#{prefix}. لم يكتمل باقي التحديث: #{reason}"
      end
      private_class_method :partial_progress_message

      # Recalculate the settlement/trust item's referral from direct company
      # children before refreshing its tender and financial summaries.
      def self.refresh_company_referral(company, settlement_item)
        unless company.parent_id.to_i == settlement_item.id.to_i
          return { status: :not_direct_child, company_id: company.id, parent_id: company.parent_id,
                   expected_parent_id: settlement_item.id }
        end

        company_tracker_id = Configuration.tender_tracker_id(:company)
        companies = Issue.where(parent_id: settlement_item.id, tracker_id: company_tracker_id)
        referral_field = Configuration.tender_field_id(:referral)
        observed_field = Configuration.tender_field_id(:observed)
        savings_field = Configuration.tender_field_id(:savings)
        paid_field = Configuration.tender_field_id(:paid)
        unpaid_field = Configuration.tender_field_id(:unpaid)
        company_values = Rails.logger.debug? ? CustomValue.where(customized_type: 'Issue',
                                           customized_id: companies.reselect('issues.id'),
                                           custom_field_id: referral_field).pluck(:customized_id, :value) : []
        referral_total = Services::CustomValueSum.call(scope: companies, field_id: referral_field).round(3)
        observed = stored_field_value(settlement_item, observed_field)
        before = source_financial_snapshot(settlement_item)
        paid = stored_field_value(settlement_item, paid_field)
        # unpaid = referral - paid, the same formula as the payments rollup.
        updates = { referral_field => referral_total, savings_field => (referral_total.zero? ? BigDecimal('0') : (observed - referral_total).round(3)),
                    unpaid_field => (referral_total - paid).round(3) }

        persist_issue_values(settlement_item.id, updates)

        {
          company_tracker_id: company_tracker_id,
          company_ids: company_values.map(&:first),
          company_referral_values: company_values.to_h,
          referral_field_id: referral_field,
          referral_total: referral_total,
          settlement_observed: observed,
          settlement_before: before,
          settlement_after: source_financial_snapshot(settlement_item)
        }
      end
      private_class_method :refresh_company_referral

      def self.matching_position(issue, trust_item)
        criteria = position_match_criteria(issue, trust_item)
        if criteria[:value].blank?
          log(:error, "position_match_empty issue_id=#{issue.id} criteria=#{criteria.inspect}")
          return
        end

        scope = Issue.joins(:custom_values).where(project_id: issue.project_id,
                                                  tracker_id: Configuration.id(:trackers, :tender_financial_position),
                                                  custom_values: { custom_field_id: criteria[:field_id], value: criteria[:value].to_s })
        match = scope.order(:id).first
        # The count only feeds the debug line; skip the extra query otherwise.
        match_count = Rails.logger.debug? ? scope.distinct.count('issues.id') : nil
        log(:debug, "position_match_result issue_id=#{issue.id} criteria=#{criteria.inspect} match_count=#{match_count.inspect} position_id=#{match&.id.inspect}")
        match
      end
      private_class_method :matching_position

      def self.position_match_criteria(issue, trust_item)
        if trust_item
          { field_id: Configuration.id(:fields, :tender_budget_key), value: trust_budget_code(issue), source: :general_and_subnumber }
        else
          { field_id: Configuration.id(:fields, :tender_tracker_type), value: issue.tracker_id.to_s, source: :tracker_id }
        end
      end
      private_class_method :position_match_criteria

      def self.reserve_match_criteria(position, trust_item)
        field_id = Configuration.id(:fields, trust_item ? :trust_annual_bucket : :tender_annual_bucket)
        { field_id: field_id, value: position.custom_field_value(field_id).to_s,
          project_excluded: position.project_id, tracker_id: Configuration.id(:trackers, :tender_annual_reserve) }
      end
      private_class_method :reserve_match_criteria

      def self.financial_snapshot(issue)
        stored_values = CustomValue.where(customized_type: 'Issue', customized_id: issue.id,
                                          custom_field_id: SUMMARY_FIELDS.values).pluck(:custom_field_id, :value).to_h
        SUMMARY_FIELDS.each_with_object({}) do |(role, field_id), values|
          values["#{role}(#{field_id})"] = FinancialMath.decimal(stored_values[field_id]).round(3)
        end
      rescue StandardError => e
        { snapshot_error: "#{e.class}: #{e.message}" }
      end
      private_class_method :financial_snapshot

      def self.source_financial_snapshot(issue)
        field_ids = FIELD_ROLES.map { |role| Configuration.tender_field_id(role) }
        stored_values = CustomValue.where(customized_type: 'Issue', customized_id: issue.id,
                                          custom_field_id: field_ids).pluck(:custom_field_id, :value).to_h
        FIELD_ROLES.each_with_object({}) do |role, values|
          field_id = Configuration.tender_field_id(role)
          values["#{role}(#{field_id})"] = FinancialMath.decimal(stored_values[field_id]).round(3)
        end
      rescue StandardError => e
        { snapshot_error: "#{e.class}: #{e.message}" }
      end
      private_class_method :source_financial_snapshot

      def self.set_result(issue, status, message, details = {})
        issue.instance_variable_set(RESULT_IVAR, { status: status, message: message, details: details })
      end
      private_class_method :set_result

      def self.log(level, message)
        Rails.logger.public_send(level, "[redmine_my_rules][tender_financial] #{message}")
      end
      private_class_method :log

      def self.ensure_related_issue_link(issue, position)
        return :already_exists if related_issue_link_exists?(issue, position)

        first_id, second_id = [issue.id, position.id].sort
        IssueRelation.create!(issue_from_id: first_id, issue_to_id: second_id, relation_type: 'relates')
        related_issue_link_exists?(issue, position) ? :created : :failed
      rescue ActiveRecord::RecordInvalid => e
        log(:error, "related_issue_link_failed issue_id=#{issue.id} position_id=#{position.id} errors=#{e.record.errors.full_messages.inspect}")
        :failed
      rescue StandardError => e
        log(:error, "related_issue_link_exception issue_id=#{issue.id} position_id=#{position.id} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).first(8).join(' | ')}")
        :failed
      end
      private_class_method :ensure_related_issue_link

      def self.related_issue_link_exists?(issue, position)
        first_id, second_id = [issue.id, position.id].sort
        IssueRelation.where(relation_type: 'relates')
                     .where('(issue_from_id = ? AND issue_to_id = ?) OR (issue_from_id = ? AND issue_to_id = ?)',
                            first_id, second_id, second_id, first_id).exists?
      end
      private_class_method :related_issue_link_exists?

      def self.matching_reserve(position, trust_item)
        # Trust reserve issues (tracker 212) are grouped by field 564, while
        # tracker 184 is selected by its general/sub-number key in field 541.
        criteria = reserve_match_criteria(position, trust_item)
        field_id = criteria[:field_id]
        value = criteria[:value]
        return if value.blank?

        reserve = Issue.joins(:custom_values)
             .where(tracker_id: criteria[:tracker_id], custom_values: { custom_field_id: field_id, value: value })
             .where.not(project_id: position.project_id)
             .order(:id).first
        log(:debug, "reserve_match position_id=#{position.id} criteria=#{criteria.inspect} result_id=#{reserve&.id.inspect}")
        reserve
      end
      private_class_method :matching_reserve

      def self.trust_budget_code(issue)
        budget_key_field = Configuration.id(:fields, :tender_budget_key)
        existing_code = issue.custom_field_value(budget_key_field).to_s
        if existing_code.present?
          log(:debug, "trust_budget_key issue_id=#{issue.id} source=existing_field value=#{existing_code.inspect}")
          return existing_code.to_i
        end

        main_field = Configuration.id(:fields, :trust_budget_reserve)
        sub_field = Configuration.id(:fields, :trust_budget_subnumber)
        main_id = issue.custom_field_value(main_field).to_i
        sub_id = issue.custom_field_value(sub_field).to_i
        main = CustomFieldEnumeration.find_by(id: main_id, custom_field_id: main_field)&.name.to_s
        sub = CustomFieldEnumeration.find_by(id: sub_id, custom_field_id: sub_field)&.name.to_s
        if main.blank? || sub.blank?
          log(:error, "trust_budget_key_missing issue_id=#{issue.id} main_field=#{main_field} main_id=#{main_id} main_name=#{main.inspect} sub_field=#{sub_field} sub_id=#{sub_id} sub_name=#{sub.inspect}")
          return
        end

        code = "#{main}#{sub}".to_i
        log(:debug, "trust_budget_key issue_id=#{issue.id} main=#{main.inspect} sub=#{sub.inspect} combined=#{code}")
        code
      end
      private_class_method :trust_budget_code
    end
  end
end
