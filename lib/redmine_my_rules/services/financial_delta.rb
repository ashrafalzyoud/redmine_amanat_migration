# frozen_string_literal: true
require 'bigdecimal'
module RedmineMyRules
  module Services
    # Fast path for an existing item, company or payment in the same hierarchy and state.
    # Complex membership/status changes deliberately use the authoritative rebuild.
    module FinancialDelta
      IVAR = :@redmine_financial_delta
      ROLES = %i[observed referral paid unpaid submitted savings].freeze
      PAYMENT_ROLES = %i[paid unpaid submitted].freeze
      SUMMARY = { observed: 456, referral: 458, paid: 459, unpaid: 460, submitted: 488, savings: 465 }.freeze
      def self.decimal(value)
        BigDecimal(value.to_s)
      end
      def self.read(id, fields)
        rows = CustomValue.where(customized_type: 'Issue', customized_id: id, custom_field_id: fields).lock.to_a
        raise ArgumentError, 'missing or duplicate financial fields' unless rows.size == fields.uniq.size && rows.map(&:custom_field_id).uniq.size == fields.uniq.size
        rows.to_h { |row| [row.custom_field_id, decimal(row.value)] }
      end
      # Fields whose change moves an item to another position/reserve.
      def self.budget_key_field_ids
        [Configuration.id(:fields, :tender_budget_key), Configuration.id(:fields, :trust_budget_reserve),
         Configuration.id(:fields, :trust_budget_subnumber), 536, 537, 539, 418].uniq
      end
      # True when an unsaved change alters the budget key or financial class.
      def self.budget_key_changed?(issue)
        return false unless issue.respond_to?(:persisted?) && issue.persisted?

        budget_key_field_ids.any? do |field_id|
          row = issue.custom_value_for(field_id)
          row && issue.custom_field_value(field_id).to_s != row.value_was.to_s
        end
      end
      def self.capture(issue)
        return unless Configuration.setting('financial_delta_updates').to_s == '1'
        return unless issue.persisted? && WorkflowRunner.financial_project?(issue.project)
        return unless Issue.connection.transaction_open?
        return if %w[project_id tracker_id parent_id status_id done_ratio].any? { |key| issue.public_send("#{key}_changed?") }
        tracker = issue.tracker_id.to_i
        tender_module_enabled = issue.project.module_enabled?('tenders')
        company = nil
        if tender_module_enabled && tracker == Configuration.tender_tracker_id(:payment)
          company = issue.parent
          return unless company && company.tracker_id.to_i == Configuration.tender_tracker_id(:company)
          source = company.parent
        elsif tender_module_enabled && tracker == Configuration.tender_tracker_id(:company)
          company = issue
          source = issue.parent
        else
          source = issue
        end
        return unless source && source.project_id == issue.project_id
        return if company && company.project_id != issue.project_id
        # If the budget key changes, rebuild instead of applying a delta.
        return if budget_key_changed?(issue)
        return unless (Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)).include?(source.tracker_id.to_i)
        position = TenderFinancialRefresh.financial_position_for(source)
        reserve = position&.parent
        return unless reserve && reserve.tracker_id.to_i == Configuration.id(:trackers, :tender_annual_reserve)
        return unless position.custom_field_value(448).to_i == source.tracker_id.to_i
        # Serialize updates to the same annual allocation before taking current snapshots.
        Issue.lock.find(reserve.id)
        Issue.lock.find(position.id)
        Issue.lock.find(source.id)
        Issue.lock.find(company.id) if company && company.id != source.id
        return unless position.reload.parent_id == reserve.id
        fields = ROLES.to_h { |role| [role, Configuration.tender_field_id(role)] }
        { source_id: source.id, parent_id: issue.parent_id, position_id: position.id, reserve_id: reserve.id,
          fields: fields, before: read(source.id, fields.values) }
      rescue ArgumentError, KeyError
        nil
      end
      def self.apply(issue, position, reserve)
        context = issue.instance_variable_get(IVAR)
        return false unless context && position.id == context[:position_id] && reserve.id == context[:reserve_id]
        return false unless issue.parent_id == context[:parent_id] && position.parent_id == reserve.id
        return false if %w[project_id tracker_id parent_id status_id done_ratio].any? { |key| issue.respond_to?("saved_change_to_#{key}?") && issue.public_send("saved_change_to_#{key}?") }
        # One save applies its delta once: a second call for the same save
        # (another callback, a re-run) must not subtract or add it again.
        return true if context[:applied]

        fields = context.fetch(:fields)
        after = read(context.fetch(:source_id), fields.values)
        deltas = ROLES.to_h { |role| [SUMMARY.fetch(role), after.fetch(fields.fetch(role)) - context.fetch(:before).fetch(fields.fetch(role))] }
        deltas.reject! { |_field, value| value.zero? }
        return true if deltas.empty?
        position_values = read(position.id, SUMMARY.values + [454, 469, 696, 468, 529, 709, 608])
        reserve_values = read(reserve.id, SUMMARY.values + [696, 468, 608])
        position_updates = deltas.to_h { |field, delta| [field, position_values.fetch(field) + delta] }
        reserve_updates = deltas.to_h { |field, delta| [field, reserve_values.fetch(field) + delta] }
        if deltas.key?(456)
          position_updates[468] = position_values.fetch(468) - deltas.fetch(456)
          reserve_updates[468] = reserve_values.fetch(468) - deltas.fetch(456)
        end
        if deltas.key?(458)
          old_referral = context.fetch(:before).fetch(fields.fetch(:referral))
          new_referral = after.fetch(fields.fetch(:referral))
          count_change = (new_referral.positive? ? 1 : 0) - (old_referral.positive? ? 1 : 0)
          position_updates[529] = position_values.fetch(529) + count_change
          position_updates[709] = position_values.fetch(709) - count_change
        end
        if deltas.key?(456) || deltas.key?(458)
          # 608 = observed of the items that have a referral value.
          before = context.fetch(:before)
          old_referred = before.fetch(fields.fetch(:referral)).positive? ? before.fetch(fields.fetch(:observed)) : 0
          new_referred = after.fetch(fields.fetch(:referral)).positive? ? after.fetch(fields.fetch(:observed)) : 0
          referred_change = new_referred - old_referred
          unless referred_change.zero?
            position_updates[608] = position_values.fetch(608) + referred_change
            reserve_updates[608] = reserve_values.fetch(608) + referred_change
          end
          # Position savings = referred observed (608) - referral (458); the reserve follows the position change.
          new_savings = (position_updates.fetch(608, position_values.fetch(608)) -
                         position_updates.fetch(458, position_values.fetch(458))).round(3)
          position_updates[465] = new_savings
          reserve_updates[465] = (reserve_values.fetch(465) + new_savings - position_values.fetch(465)).round(3)
        end
        if deltas.key?(459) || deltas.key?(458)
          position_updates[461] = percentage(position_updates.fetch(459, position_values.fetch(459)), position_updates.fetch(458, position_values.fetch(458)))
          reserve_updates[461] = percentage(reserve_updates.fetch(459, reserve_values.fetch(459)), reserve_updates.fetch(458, reserve_values.fetch(458)))
          if deltas.key?(459) && position_values.fetch(469).to_i != 443 && position_values.fetch(454).positive?
            position_updates[696] = position_updates.fetch(459) / position_values.fetch(454)
            # Annual average uses all matching financial positions, not only this project.
            bucket = Configuration.tender_tracker_ids(:trust).include?(position.custom_field_value(448).to_i) ? 564 : 563
            scope = Issue.joins(:custom_values).where(tracker_id: Configuration.id(:trackers, :tender_financial_position),
              custom_values: { custom_field_id: bucket, value: position.custom_field_value(bucket).to_i.to_s })
            count = scope.distinct.count('issues.id')
            return false if count.zero?
            sum = CustomValueSum.call(scope: scope, field_id: 696)
            reserve_updates[696] = (sum - position_values.fetch(696) + position_updates.fetch(696)).round(3) / count
          end
        end
        Issue.transaction(requires_new: true) do
          write(position.id, position_updates)
          write(reserve.id, reserve_updates)
        end
        context[:applied] = true
        true
      rescue ArgumentError, KeyError
        false
      end
      def self.percentage(n, d)
        d.zero? ? 0 : n / d * 100
      end
      def self.write(id, updates)
        updates.each do |field, value|
          row = CustomValue.find_or_initialize_by(customized_type: 'Issue', customized_id: id, custom_field_id: field)
          next if FinancialMath.same_numeric_value?(row.value, value)
          row.value = value.is_a?(BigDecimal) ? value.to_s('F') : value.to_s
          row.save!(validate: false)
        end
        Issue.where(id: id).update_all(updated_on: Time.current)
      end
    end
  end
end
