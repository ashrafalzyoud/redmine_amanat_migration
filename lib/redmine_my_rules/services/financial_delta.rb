# frozen_string_literal: true
require 'bigdecimal'
module RedmineMyRules
  module Services
    # Fast path for an existing payment in the same hierarchy and state.
    # Complex membership/status changes deliberately use the authoritative rebuild.
    module FinancialDelta
      IVAR = :@redmine_financial_delta
      ROLES = %i[paid unpaid submitted].freeze
      SUMMARY = { paid: 459, unpaid: 460, submitted: 488 }.freeze
      def self.decimal(value)
        BigDecimal(value.to_s)
      end
      def self.read(id, fields)
        rows = CustomValue.where(customized_type: 'Issue', customized_id: id, custom_field_id: fields).lock.to_a
        raise ArgumentError, 'missing or duplicate financial fields' unless rows.size == fields.uniq.size && rows.map(&:custom_field_id).uniq.size == fields.uniq.size
        rows.to_h { |row| [row.custom_field_id, decimal(row.value)] }
      end
      def self.capture(issue)
        return unless Configuration.setting('financial_delta_updates').to_s == '1'
        return unless issue.persisted? && issue.project&.module_enabled?('tenders')
        return unless issue.tracker_id.to_i == Configuration.tender_tracker_id(:payment)
        return unless Issue.connection.transaction_open?
        return if %w[project_id tracker_id parent_id status_id done_ratio].any? { |key| issue.public_send("#{key}_changed?") }
        company = issue.parent
        source = company&.parent
        return unless source && company.tracker_id.to_i == Configuration.tender_tracker_id(:company)
        return unless source.project_id == issue.project_id && company.project_id == issue.project_id
        return unless (Configuration.tender_tracker_ids(:settlement) + Configuration.tender_tracker_ids(:trust)).include?(source.tracker_id.to_i)
        position = TenderFinancialRefresh.financial_position_for(source)
        reserve = position&.parent
        return unless reserve && reserve.tracker_id.to_i == Configuration.id(:trackers, :tender_annual_reserve)
        return unless position.custom_field_value(448).to_i == source.tracker_id.to_i
        # Serialize updates to the same annual allocation before taking current snapshots.
        Issue.lock.find(reserve.id)
        Issue.lock.find(position.id)
        Issue.lock.find(source.id)
        Issue.lock.find(company.id)
        return unless position.reload.parent_id == reserve.id
        fields = ROLES.to_h { |role| [role, Configuration.tender_field_id(role)] }
        { source_id: source.id, company_id: company.id, position_id: position.id, reserve_id: reserve.id,
          fields: fields, before: read(source.id, fields.values) }
      rescue ArgumentError, KeyError
        nil
      end
      def self.apply(issue, position, reserve)
        context = issue.instance_variable_get(IVAR)
        return false unless context && position.id == context[:position_id] && reserve.id == context[:reserve_id]
        return false unless issue.parent_id == context[:company_id] && position.parent_id == reserve.id
        return false if %w[project_id tracker_id parent_id status_id done_ratio].any? { |key| issue.respond_to?("saved_change_to_#{key}?") && issue.public_send("saved_change_to_#{key}?") }
        fields = context.fetch(:fields)
        after = read(context.fetch(:source_id), fields.values)
        deltas = ROLES.to_h { |role| [SUMMARY.fetch(role), after.fetch(fields.fetch(role)) - context.fetch(:before).fetch(fields.fetch(role))] }
        deltas.reject! { |_field, value| value.zero? }
        return true if deltas.empty?
        position_values = read(position.id, [458, 459, 460, 488, 454, 469, 696])
        reserve_values = read(reserve.id, [458, 459, 460, 488, 696])
        position_updates = deltas.to_h { |field, delta| [field, position_values.fetch(field) + delta] }
        reserve_updates = deltas.to_h { |field, delta| [field, reserve_values.fetch(field) + delta] }
        if deltas.key?(459)
          position_updates[461] = percentage(position_updates.fetch(459), position_values.fetch(458))
          reserve_updates[461] = percentage(reserve_updates.fetch(459), reserve_values.fetch(458))
          if position_values.fetch(469).to_i != 443 && position_values.fetch(454).positive?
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
