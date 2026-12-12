# frozen_string_literal: true

module RedmineMyRules
  module Rules
    module Rollups
      # SQL-backed implementations of the ten total_value rollups in the export.
      class FinancialRollups
        T = ->(name) { Configuration.id(:trackers, name) }
        F = ->(name) { Configuration.id(:fields, name) }
        S = ->(name) { Configuration.id(:statuses, name) }

        RULES = [
          { workflow: 'طريقة احتساب احالة السلف', trackers: [T.call(:advance_work_item), T.call(:advance_company)], levels: 1,
            source: F.call(:referral_value), target: F.call(:referral_value),
            derived: { F.call(:savings) => [:total_minus, F.call(:observed_value)] } },
          { workflow: 'طريقة احتساب مسدد السلف', trackers: [T.call(:advance_receipt)], status: S.call(:paid), levels: 2,
            source: F.call(:paid_amount), target: F.call(:paid_amount),
            derived: { F.call(:unpaid_amount) => [:subtract, F.call(:referral_value)] } },
          { workflow: 'طريقة احتساب احالة العطاء', trackers: [T.call(:tender_work_item)], levels: 2,
            source: F.call(:referral_value), target: F.call(:referral_value),
            derived: { F.call(:savings) => [:subtract, F.call(:observed_value)] } },
          { workflow: 'طريقة احتساب مسدد العطاءات', trackers: [T.call(:tender_payment)], status: S.call(:paid), levels: 3,
            source: F.call(:paid_amount), target: F.call(:paid_amount),
            derived: { F.call(:unpaid_amount) => [:subtract, F.call(:referral_value)] } },
          { workflow: 'طريقة احتساب فاتورة الشراء المباشر', trackers: [T.call(:direct_purchase)], status: S.call(:paid), levels: 1,
            source: F.call(:paid_amount), target: F.call(:paid_amount),
            set: { F.call(:referral_value) => F.call(:observed_value) },
            derived: { F.call(:unpaid_amount) => [:subtract, F.call(:referral_value)],
                       F.call(:savings) => [:copy, F.call(:unpaid_amount)] } },
          { workflow: 'طريقة مرفوع للتسديد للسلف', trackers: [T.call(:advance_receipt)], levels: 2,
            source: F.call(:submitted_amount), target: F.call(:submitted_amount) },
          { workflow: 'طريقة مرفوع للتسديد مباشر', trackers: [T.call(:direct_purchase)], priority: 2, levels: 1,
            source: F.call(:submitted_amount), target: F.call(:submitted_amount) },
          { workflow: 'طريقة مرفوع تسديد عطاءات', trackers: [T.call(:tender_payment)], levels: 3,
            source: F.call(:submitted_amount), target: F.call(:submitted_amount) },
          { workflow: 'سلف وصل مقبوضات', trackers: [T.call(:advance_receipt)], enabled_field: F.call(:advance_receipt_enabled), enabled_value: 1,
            levels: 2, source: F.call(:advance_receipt_amount), target: F.call(:advance_receipt_amount) },
          { workflow: 'قيمة السلفة', trackers: [T.call(:advance_work_item)], levels: 1,
            source: F.call(:advance_value), target: F.call(:advance_value) }
        ].freeze

        def self.call(issue, workflow_name)
          RULES.each do |rule|
            next unless rule[:workflow] == workflow_name
            configured = configured_tender_rule(rule)
            next unless configured[:trackers].include?(issue.tracker_id)

            unless matches?(issue, configured)
              previous_status = issue.respond_to?(:status_id_before_last_save) ? issue.status_id_before_last_save : nil
              info("skip workflow=#{workflow_name.inspect} issue_id=#{issue.id} tracker_id=#{issue.tracker_id} current_status=#{issue.status_id} previous_status=#{previous_status.inspect} required_status=#{configured[:status].inspect}")
              next
            end

            info("start workflow=#{workflow_name.inspect} issue_id=#{issue.id} tracker_id=#{issue.tracker_id} status_id=#{issue.status_id} parent_id=#{issue.parent_id.inspect} levels=#{configured[:levels]} source_field=#{configured[:source]} target_field=#{configured[:target]}")
            aggregate(issue, configured)
            info("complete workflow=#{workflow_name.inspect} issue_id=#{issue.id}")
          end
        end

        # What the tender (parent of a settlement/trust item) and the item itself
        # should hold. Pure read; used by both the writer and the audit.
        TENDER_ROLES = %i[observed referral paid unpaid submitted savings].freeze

        # `roles` limits the plan to the named financial roles (default: all six).
        # A payment-only change passes %i[paid unpaid submitted], so observed,
        # referral and savings are neither summed nor rewritten.
        def self.tender_totals_plan(issue, roles: nil)
          return { status: :no_parent } unless issue.parent_id
          unless (Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)).include?(issue.tracker_id.to_i)
            return { status: :not_applicable, tracker_id: issue.tracker_id }
          end

          selected = roles.nil? ? TENDER_ROLES : (Array(roles).map(&:to_sym) & TENDER_ROLES)
          return { status: :no_roles } if selected.empty?

          ids = TENDER_ROLES.to_h { |role| [role, Configuration.tender_field_id(role)] }
          observed = ids.fetch(:observed)
          referral = ids.fetch(:referral)
          savings = ids.fetch(:savings)
          with_savings = selected.include?(:savings)
          summed_roles = selected - [:savings]
          # Savings is derived from the observed and referral totals.
          summed_roles |= %i[observed referral] if with_savings
          field_ids = selected.map { |role| ids.fetch(role) }

          issue_savings = nil
          if with_savings
            own = stored_financial_values(issue.id, [observed, referral]).transform_values { |value| Services::FinancialMath.decimal(value) }
            own_observed = own.fetch(observed, BigDecimal('0'))
            own_referral = own.fetch(referral, BigDecimal('0'))
            issue_savings = own_referral.zero? ? BigDecimal('0') : own_observed - own_referral
          end

          children = Issue.where(parent_id: issue.parent_id,
                                 tracker_id: Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust))
          totals = Services::CustomValueSum.call_many(scope: children, field_ids: summed_roles.map { |role| ids.fetch(role) })
          parent_updates = {}
          (selected - [:savings]).each { |role| parent_updates[ids.fetch(role)] = totals.fetch(ids.fetch(role)) }
          if with_savings
            parent_updates[savings] = totals.fetch(referral).zero? ? BigDecimal('0') : totals.fetch(observed) - totals.fetch(referral)
          end
          { status: :ready, savings_field: with_savings ? savings : nil, field_ids: field_ids, issue_savings: issue_savings,
            parent_updates: parent_updates, roles: selected }
        end

        # Keep the financial totals on the tender synchronized with its direct
        # settlement/trust children after their own rollups complete. By default
        # all six are refreshed; `roles` restricts the work to the named ones.
        def self.refresh_tender_observed(issue, roles: nil)
          plan = tender_totals_plan(issue, roles: roles)
          return plan unless plan[:status] == :ready

          parent_before = stored_financial_values(issue.parent_id, plan[:field_ids])
          write_values(issue.id, plan[:savings_field] => plan[:issue_savings]) if plan[:savings_field]
          write_values(issue.parent_id, plan[:parent_updates])
          { status: :updated, parent_id: issue.parent_id, source_savings: plan[:issue_savings],
            parent_before: parent_before, parent_after: plan[:parent_updates], roles: plan[:roles] }
        end
        private_class_method :refresh_tender_observed

        # Read-only: differences between the tender plan and stored values.
        def self.audit_tender_totals(issue)
          plan = tender_totals_plan(issue)
          return [] unless plan[:status] == :ready

          rule = { workflow: 'مجاميع بند العطاء (الحقول الستة)' }
          parent = Struct.new(:id).new(issue.parent_id)
          own = Struct.new(:id).new(issue.id)
          findings = audit_findings(parent, rule, 0, plan[:parent_updates],
                                    stored_financial_values(issue.parent_id, plan[:field_ids]))
          findings.concat(audit_findings(own, rule, 0, { plan[:savings_field] => plan[:issue_savings] },
                                         stored_financial_values(issue.id, [plan[:savings_field]])))
          findings
        end

        # Tracker ids that trigger a rollup workflow (to narrow audit queries).
        def self.audit_trackers(workflow_name)
          rule = RULES.find { |r| r[:workflow] == workflow_name }
          rule ? configured_tender_rule(rule)[:trackers] : []
        end

        def self.applicable_family_workflows(issue)
          RULES.filter_map do |rule|
            rule[:workflow] if matches?(issue, rule)
          end
        end

        def self.refresh_tender_observed_for_issue(issue, roles: nil)
          refresh_tender_observed(issue, roles: roles)
        end

        def self.configured_tender_rule(rule)
          configured = rule.dup
          observed = Configuration.tender_field_id(:observed)
          referral = Configuration.tender_field_id(:referral)
          paid = Configuration.tender_field_id(:paid)
          unpaid = Configuration.tender_field_id(:unpaid)
          submitted = Configuration.tender_field_id(:submitted)
          savings = Configuration.tender_field_id(:savings)

          case rule[:workflow]
          when 'طريقة احتساب احالة العطاء'
            configured[:trackers] = [Configuration.tender_tracker_id(:company)]
            configured[:source] = configured[:target] = referral
            configured[:derived] = { savings => [:savings, observed], unpaid => [:total_minus, paid] }
          when 'طريقة احتساب مسدد العطاءات'
            configured[:trackers] = [Configuration.tender_tracker_id(:payment)]
            configured[:source] = configured[:target] = paid
            configured[:derived] = { unpaid => [:subtract, referral] }
          when 'طريقة مرفوع تسديد عطاءات'
            configured[:trackers] = [Configuration.tender_tracker_id(:payment)]
            configured[:source] = configured[:target] = submitted
          end
          configured
        end
        private_class_method :configured_tender_rule

        def self.matches?(issue, rule)
          return false unless rule[:trackers].include?(issue.tracker_id)
          if rule[:status]
            previous_status = issue.respond_to?(:status_id_before_last_save) ? issue.status_id_before_last_save : nil
            return false unless [issue.status_id, previous_status.to_i].include?(rule[:status])
          end
          return false if rule[:priority] && issue.priority_id != rule[:priority]
          return false if rule[:enabled_field] && issue.custom_field_value(rule[:enabled_field]).to_i != rule[:enabled_value]

          true
        end
        private_class_method :matches?

        def self.aggregate(issue, rule, write: true)
          findings = []
          parent = issue.parent
          rule[:levels].times do |level|
            break unless parent

            child_scope = Issue.where(parent_id: parent.id)
            if rule[:workflow] == 'طريقة احتساب احالة العطاء'
              child_tracker_ids = if level.zero?
                                    [Configuration.tender_tracker_id(:company)]
                                  else
                                    Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)
                                  end
              child_scope = child_scope.where(tracker_id: child_tracker_ids)
            elsif ['طريقة احتساب مسدد العطاءات', 'طريقة مرفوع تسديد عطاءات'].include?(rule[:workflow])
              child_tracker_ids = case level
                                  when 0 then [Configuration.tender_tracker_id(:payment)]
                                  when 1 then [Configuration.tender_tracker_id(:company)]
                                  else Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)
                                  end
              child_scope = child_scope.where(tracker_id: child_tracker_ids)
            end
            child_scope = child_scope.where(status_id: rule[:status]) if level.zero? && rule[:status]
            total = Services::CustomValueSum.call(scope: child_scope, field_id: rule[:source])
            updates = compute_updates(rule, total) { |field_id| numeric_value(parent, field_id) }
            before_values = stored_financial_values(parent.id, updates.keys)
            unless write
              findings.concat(audit_findings(parent, rule, level, updates, before_values))
              parent = parent.parent
              next
            end

            write_values(parent.id, updates)
            info("level_rollup source_issue_id=#{issue.id} level=#{level + 1} parent_id=#{parent.id} parent_tracker_id=#{parent.tracker_id} child_count=#{child_scope.count} status_filter=#{(level.zero? ? rule[:status] : nil).inspect} source_field=#{rule[:source]} aggregate=#{total.round(3).to_s('F')} before=#{before_values.inspect} after=#{updates.transform_values { |value| value.round(3).to_s('F') }.inspect}")
            parent = parent.parent
          end
          findings
        end
        private_class_method :aggregate

        # Read-only comparison of what the rollup would write against what is
        # stored now. Used by the redmine_my_rules:audit_totals rake task.
        def self.audit(issue, workflow_name)
          findings = []
          RULES.each do |rule|
            next unless rule[:workflow] == workflow_name

            configured = configured_tender_rule(rule)
            next unless configured[:trackers].include?(issue.tracker_id)

            findings.concat(aggregate(issue, configured, write: false))
          end
          findings
        end

        def self.audit_findings(parent, rule, level, updates, stored)
          updates.filter_map do |field_id, expected|
            expected_text = Services::FinancialMath.stored_value(expected)
            actual = stored[field_id]
            next if actual.nil? && Services::FinancialMath.decimal(expected).zero?
            next if Services::FinancialMath.same_numeric_value?(actual, expected_text)

            { workflow: rule[:workflow], parent_id: parent.id, level: level + 1, field_id: field_id,
              expected: expected_text.to_s, stored: actual }
          end
        end
        private_class_method :audit_findings

        # Pure calculation of the values written to the parent. The block returns
        # the parent's currently stored numeric value for a field id.
        def self.compute_updates(rule, total)
          updates = { rule[:target] => total }
          (rule[:set] || {}).each do |field_id, source_id|
            updates[field_id] = updates.fetch(source_id) { yield(source_id) }
          end
          (rule[:derived] || {}).each do |field_id, (operation, source_id)|
            source_value = updates.fetch(source_id) { yield(source_id) }
            updates[field_id] = case operation
                                when :copy then source_value
                                when :total_minus then total - source_value
                                # savings: 0 when there is no referral, otherwise observed - referral
                                when :savings then total.zero? ? BigDecimal('0') : source_value - total
                                else source_value - total
                                end
          end
          updates
        end

        def self.numeric_value(issue, field_id)
          Services::FinancialMath.decimal(CustomValue.where(customized_type: 'Issue', customized_id: issue.id, custom_field_id: field_id).pick(:value))
        end
        private_class_method :numeric_value

        def self.write_values(issue_id, updates)
          CustomValue.transaction do
            updates.each do |field_id, value|
              custom_value = CustomValue.find_or_initialize_by(customized_type: 'Issue', customized_id: issue_id,
                                                                custom_field_id: field_id)
              stored_value = Services::FinancialMath.stored_value(value)
              next if !custom_value.new_record? && Services::FinancialMath.same_numeric_value?(custom_value.value, stored_value)

              action = custom_value.new_record? ? 'created' : 'updated'
              custom_value.value = stored_value.to_s
              custom_value.save!(validate: false)
              info("field_write issue_id=#{issue_id} field_id=#{field_id} action=#{action} value=#{custom_value.value.inspect}")
            end
          end
          verify_persisted_values!(issue_id, updates)
        end
        private_class_method :write_values

        def self.verify_persisted_values!(issue_id, expected_values)
          stored = CustomValue.where(customized_type: 'Issue', customized_id: issue_id,
                                     custom_field_id: expected_values.keys).pluck(:custom_field_id, :value).to_h
          mismatches = expected_values.each_with_object({}) do |(field_id, expected), result|
            actual = stored[field_id]
            stored_expected = Services::FinancialMath.stored_value(expected)
            result[field_id] = { expected: stored_expected, actual: actual } unless Services::FinancialMath.same_numeric_value?(actual, stored_expected)
          end
          return true if mismatches.empty?

          raise "Financial rollup write verification failed for issue ##{issue_id}: #{mismatches.inspect}"
        end
        private_class_method :verify_persisted_values!

        def self.stored_financial_values(issue_id, field_ids)
          CustomValue.where(customized_type: 'Issue', customized_id: issue_id, custom_field_id: field_ids)
                     .pluck(:custom_field_id, :value).to_h
        end
        private_class_method :stored_financial_values

        def self.info(message)
          Rails.logger.debug("[redmine_my_rules][tender_rollup] #{message}")
        end
        private_class_method :info
      end
    end
  end
end
