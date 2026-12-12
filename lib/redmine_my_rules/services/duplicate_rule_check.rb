# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Read-only. My Rules replaces the redmine_custom_workflows plugin by running the
    # same scripts itself. If that plugin is still installed with active workflows of
    # the same names, every save runs the rule twice (two deductions, two rollups).
    # This only reports the overlap; it never disables or changes anything.
    module DuplicateRuleCheck
      module_function

      def normalize(name)
        name.to_s.gsub(/[[:space:]]+/, ' ').strip
      end

      def model
        return unless Object.const_defined?('CustomWorkflow')

        klass = Object.const_get('CustomWorkflow')
        columns = klass.respond_to?(:column_names) ? klass.column_names : []
        columns.include?('name') ? klass : nil
      rescue StandardError
        nil
      end

      def my_rule_names
        WorkflowRunner::MANIFEST.to_h { |item| [normalize(item.fetch('name')), item.fetch('name')] }
      end

      # { status: :not_installed }
      # { status: :ok, active_custom_workflows: n }
      # { status: :overlap, overlaps: [names...], active_custom_workflows: n }
      # { status: :unknown, error: "..." }
      def call
        klass = model
        return { status: :not_installed } unless klass

        scope = klass.column_names.include?('active') ? klass.where(active: true) : klass.all
        active = scope.pluck(:name).map { |n| normalize(n) }.reject(&:empty?)
        mine = my_rule_names
        overlaps = (active & mine.keys).map { |n| mine[n] }.sort
        status = overlaps.empty? ? :ok : :overlap
        { status: status, overlaps: overlaps, active_custom_workflows: active.size }
      rescue StandardError => e
        { status: :unknown, error: "#{e.class}: #{e.message}" }
      end

      # One log line per process at boot; never raises.
      def warn_once
        return if @warned

        @warned = true
        result = call
        return unless result[:status] == :overlap

        Rails.logger.error("[redmine_my_rules][duplicate_rules] #{result[:overlaps].size} rule(s) exist and are ACTIVE in both My Rules " \
                           "and Custom Workflows and will run twice per save: #{result[:overlaps].first(10).inspect}. " \
                           'Deactivate the Custom Workflows copies after verifying My Rules.')
      rescue StandardError
        nil
      end
    end
  end
end
