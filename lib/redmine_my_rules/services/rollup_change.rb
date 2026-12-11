# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Decides, before an issue is saved, whether the SQL financial rollups have
    # anything to recalculate. Fail-safe: whenever unsure the answer is true.
    module RollupChange
      WATCHED_ATTRIBUTES = %w[status_id parent_id tracker_id project_id priority_id done_ratio].freeze

      def self.needed?(issue)
        return true unless Configuration.skip_unchanged_rollups?
        return true if issue.new_record?
        return true if WATCHED_ATTRIBUTES.any? { |name| attribute_changed?(issue, name) }

        watched_field_changed?(issue)
      rescue StandardError => e
        Rails.logger.warn("[redmine_my_rules][rollup_change] check_failed class=#{e.class} message=#{e.message.inspect}") if defined?(Rails)
        true
      end

      def self.attribute_changed?(issue, name)
        return true unless issue.respond_to?("#{name}_changed?")

        issue.public_send("#{name}_changed?")
      end

      def self.watched_field_ids
        ids = []
        Rules::Rollups::FinancialRollups::RULES.each do |rule|
          ids.push(rule[:source], rule[:target], rule[:enabled_field])
          ids.concat((rule[:set] || {}).values)
        end
        %i[observed referral paid unpaid submitted savings].each { |role| ids << Configuration.tender_field_id(role) }
        ids.concat([448, 454, 469, 541, 563, 564, 536, 537, 539, 418])
        ids.compact.map(&:to_i).uniq
      end

      def self.watched_field_changed?(issue)
        ids = watched_field_ids
        issue.custom_field_values.any? do |cfv|
          next false unless ids.include?(cfv.custom_field_id.to_i)
          return true unless cfv.respond_to?(:value_was)

          cfv.value.to_s != cfv.value_was.to_s
        end
      end
    end
  end
end
