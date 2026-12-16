# frozen_string_literal: true

module RedmineMyRules
  class WorkflowRunner
    ROOT = File.expand_path('../..', __dir__)
    MANIFEST = YAML.load_file(File.join(ROOT, 'config', 'workflows.yml')).freeze
    SORTED_MANIFEST = MANIFEST.sort_by { |workflow| [workflow.fetch('position'), workflow.fetch('sequence')] }.freeze
    EVENT_INDEX = SORTED_MANIFEST.flat_map do |workflow|
      workflow.fetch('events', {}).keys.map { |event| [[workflow.fetch('observable'), event], workflow] }
    end.group_by(&:first).transform_values { |pairs| pairs.map(&:last).freeze }.freeze
    EMPTY_RULES = [].freeze
    TOPIC_MODULES = {
      'tenders' => :tenders,
      'advances' => :advances,
      'direct_purchase' => :direct_purchase,
      'procurement' => :procurement,
      'shared' => :shared_rules
    }.freeze
    FINANCIAL_SHARED_WORKFLOW_KEYS = %w[001_25dcbc16 002_802d8a24].freeze
    RUNNING_WORKFLOW_KEY = :redmine_my_rules_running_workflow_object
    RECALCULATED_PARENT_KEY = :redmine_my_rules_recalculated_parent_id
    SCRIPT_SOURCES = SORTED_MANIFEST.each_with_object({}) do |workflow, sources|
      workflow.fetch('events', {}).each_value do |relative_path|
        path = File.join(ROOT, relative_path)
        sources[path] = File.read(path).freeze
      end
    end.freeze
    # NOTE: plain quoted strings. A %w[] list would split every name on its
    # spaces and no workflow would ever match (bug in 0.1.5-0.1.13).
    ROLLUP_WORKFLOWS = [
      'طريقة احتساب احالة السلف',
      'طريقة احتساب مسدد السلف',
      'طريقة احتساب احالة العطاء',
      'طريقة احتساب مسدد العطاءات',
      'طريقة احتساب فاتورة الشراء المباشر',
      'طريقة مرفوع للتسديد للسلف',
      'طريقة مرفوع للتسديد مباشر',
      'طريقة مرفوع تسديد عطاءات',
      'سلف وصل مقبوضات',
      'قيمة السلفة'
    ].freeze

    class << self
      # only: optional rule key or name; used by the simulator to run one rule.
      def call(object, event, only: nil)
        observable = observable_for(object)
        return true unless observable

        overrides = script_overrides
        ran = 0
        object.instance_variable_set(:@redmine_my_rules_last_run_count, 0)
        ordered_rules(EVENT_INDEX.fetch([observable, event.to_s], EMPTY_RULES)).each do |workflow|
          begin
            next unless workflow.fetch('observable') == observable
            next unless workflow.fetch('events', {}).key?(event.to_s)
            next if only && ![workflow.fetch('key'), workflow.fetch('name')].include?(only.to_s)
            relative_path = workflow.fetch('events').fetch(event.to_s)
            path = File.join(ROOT, relative_path)
            next unless script_enabled?(workflow, relative_path)
            next unless enabled_for_project?(workflow, object, topic: script_topic(workflow, relative_path))
            next unless trigger_fields_changed?(workflow, object, event)
            # A same-named Custom Workflows rule already runs it (opt-in policy).
            next if Services::DuplicateRuleCheck.skip?(workflow.fetch('name'), project_id(object))

            perf_token = Services::PerformanceMonitor.start if defined?(Services::PerformanceMonitor)
            rule_error = nil
            rule_success = false
            ran += 1
            object.instance_variable_set(:@redmine_my_rules_last_run_count, ran)
            if observable == 'issue' && event.to_s == 'after_save' && ROLLUP_WORKFLOWS.include?(workflow.fetch('name')) &&
               rollup_needed?(object)
              Rules::Rollups::FinancialRollups.call(object, workflow.fetch('name'))
            end

            if observable == 'issue' && event.to_s == 'before_save' &&
               !overrides.key?(relative_path) && Services::FinancialPositionCalculator.handles?(workflow.fetch('name'))
              Services::FinancialPositionCalculator.call(object, workflow.fetch('name'))
              rule_success = object.errors.empty?
              next
            end

            object.instance_variable_set("@#{observable}", object)
            execute_script(object, overrides.fetch(relative_path) { SCRIPT_SOURCES.fetch(path) }, path)
            rule_success = !object.respond_to?(:errors) || object.errors.empty?
          rescue StandardError, ScriptError => e
            # A deadlock already rolled the transaction back: hand it to the
            # outer retry (when enabled) instead of turning it into a form error.
            raise if Services::DeadlockRetry.enabled? && Services::DeadlockRetry.deadlock?(e)

            rule_error = e
            Rails.logger.error("[redmine_my_rules] #{workflow['name']} (#{observable}.#{event}) on ##{object.id}: #{e.class}: #{e.message}\n#{e.backtrace&.join("\n")}")
            object.errors.add(:base, "تعذر تنفيذ القاعدة «#{workflow['name']}»: #{e.message}") if object.respond_to?(:errors)
            return false
          ensure
            if perf_token && defined?(Services::PerformanceMonitor)
              Services::PerformanceMonitor.finish(perf_token, workflow.fetch('name'), rule_success, object: object, error: rule_error)
            end
            perf_token = nil
          end
        end

        true
      end

      # Administrator-defined execution order (lower first); ties keep the
      # manifest order. No overrides means the precomputed order is used as is.
      def ordered_rules(rules)
        overrides = ProjectRuleSettings.rule_order
        return rules if overrides.empty? || rules.size < 2

        rules.each_with_index.sort_by do |workflow, index|
          [overrides.fetch(workflow.fetch('key'), nil) || overrides.fetch(workflow.fetch('key').to_sym, nil) || 0, index]
        end.map(&:first)
      rescue StandardError
        rules
      end

      # Optional restriction: run before_save rules for existing issues only
      # when one of the configured custom fields changed. Any doubt (new
      # record, unknown object, error) means the rule runs.
      def trigger_fields_changed?(workflow, object, event)
        options = ProjectRuleSettings.rule_options[workflow.fetch('key')]
        fields = options && Array(options['only_when_fields_change'])
        return true if fields.blank? || event.to_s != 'before_save'
        return true unless object.respond_to?(:new_record?) && !object.new_record? && object.respond_to?(:custom_value_for)

        fields.any? do |id|
          value = object.custom_value_for(id)
          value.nil? || value.value.to_s != value.value_was.to_s
        end
      rescue StandardError
        true
      end

      def enabled_for_workflow_name?(name, object)
        workflow = MANIFEST.find { |item| item.fetch('name') == name }
        return false unless workflow

        workflow.fetch('events', {}).any? do |_event, relative_path|
          script_enabled?(workflow, relative_path) &&
            enabled_for_project?(workflow, object, topic: script_topic(workflow, relative_path))
        end
      end

      def financial_project?(project)
        return false unless project
        return true if TOPIC_MODULES.values.any? { |name| project.module_enabled?(name.to_s) }

        ProjectRuleSettings.explicit_selection?(project.id) &&
          (ProjectRuleSettings.selected_keys(project.id) & FINANCIAL_SHARED_WORKFLOW_KEYS).any?
      end

      def automatic_issue_update?(issue)
        source = Thread.current[RUNNING_WORKFLOW_KEY]
        parent_id = Thread.current[RECALCULATED_PARENT_KEY]
        (source && !source.equal?(issue)) || (parent_id && issue.id == parent_id)
      end

      def with_recalculated_parent(parent_id)
        previous_parent = Thread.current[RECALCULATED_PARENT_KEY]
        Thread.current[RECALCULATED_PARENT_KEY] = parent_id
        yield
      ensure
        Thread.current[RECALCULATED_PARENT_KEY] = previous_parent
      end

      def reconcile_assignment_watchers(issue)
        rule = MANIFEST.find { |entry| entry.fetch('key') == ProjectRuleSettings::UNIFIED_ASSIGNMENT_KEY }
        path = File.join(ROOT, rule.fetch('events').fetch('after_save'))
        execute_script(issue, effective_source(rule.fetch('events').fetch('after_save')), path)
      end

      def script_overrides
        return {} unless defined?(AmanatWorkflowScript) && AmanatWorkflowScript.table_exists?

        AmanatWorkflowScript.pluck(:script_path, :source).to_h
      end

      def effective_source(relative_path, overrides: script_overrides)
        overrides.fetch(relative_path) { SCRIPT_SOURCES.fetch(File.join(ROOT, relative_path)) }
      end

      # Keep stored settings keys stable when files move into topic folders.
      def settings_path(relative_path)
        assignment_rule = MANIFEST.find do |rule|
          ProjectRuleSettings::ASSIGNMENT_KEYS.include?(rule.fetch('key')) && rule.fetch('events')['after_save'] == relative_path
        end
        relative_path = assignment_rule.fetch('events').fetch('before_save') if assignment_rule
        File.join('workflows', File.basename(relative_path))
      end

      def script_topic(workflow, relative_path)
        relative_path = settings_path(relative_path)
        configured_topics = Configuration.setting('workflow_script_topics') || {}
        topic = configured_topics[relative_path] || configured_topics[relative_path.to_sym]
        topic = workflow.fetch('topic', 'shared') unless TOPIC_MODULES.key?(topic.to_s)
        topic.to_s
      end

      def script_enabled?(workflow, relative_path)
        relative_path = settings_path(relative_path)
        configured = Configuration.setting('workflow_script_enabled') || {}
        value = if configured.key?(relative_path)
                  configured[relative_path]
                elsif configured.key?(relative_path.to_sym)
                  configured[relative_path.to_sym]
                else
                  return ProjectRuleSettings::DEFAULT_WORKFLOW_KEYS.include?(workflow.fetch('key'))
                end
        value.to_s == '1'
      end

      private

      # Computed in before_save (see WorkflowPatch); nil means "unknown" => recalc.
      def rollup_needed?(object)
        flag = object.instance_variable_get(:@redmine_my_rules_rollup_needed)
        flag.nil? ? true : flag
      end

      # Keep script-level `return` local to this invocation so it cannot exit
      # call and prevent later enabled workflow scripts from running.
      def execute_script(object, source, path)
        previous_object = Thread.current[RUNNING_WORKFLOW_KEY]
        Thread.current[RUNNING_WORKFLOW_KEY] = previous_object || object
        object.instance_eval(source, path, 1)
      ensure
        Thread.current[RUNNING_WORKFLOW_KEY] = previous_object
      end

      def observable_for(object)
        name = object.class.name.to_s.split('::').last
        { 'Issue' => 'issue', 'Invoice' => 'invoice', 'Contact' => 'contact', 'Attachment' => 'attachment' }[name]
      end

      def enabled_for_project?(workflow, object, topic: nil)
        return true if workflow.fetch('observable') == 'contact' && workflow.fetch('for_all', false)

        project_id_value = project_id(object)
        return false unless project_id_value.positive? && ProjectRuleSettings.enabled?(project_id_value, workflow.fetch('key'))

        project = object.respond_to?(:project) ? object.project : nil
        project ||= object.container&.project if object.respond_to?(:container)
        topic_name = (topic || workflow.fetch('topic', 'shared')).to_s
        module_name = TOPIC_MODULES[topic_name]
        return false unless project

        key = workflow.fetch('key')
        if ProjectRuleSettings::ASSIGNMENT_KEYS.include?(key)
          procurement_tracker = [121, 122, 123, 124, 232, 233, 234, 235].include?(object.tracker_id.to_i)
          return procurement_tracker && project.module_enabled?(module_name.to_s) if key == ProjectRuleSettings::PROCUREMENT_ASSIGNMENT_KEY
          return false if procurement_tracker && procurement_assignment_enabled?(project, project_id_value)
        end

        return true if module_name && project.module_enabled?(module_name.to_s)
        return false unless topic_name == 'shared'

        if FINANCIAL_SHARED_WORKFLOW_KEYS.include?(workflow.fetch('key'))
          return financial_project?(project)
        end

        workflow.fetch('key') == '018_85c4d3e2' && project.module_enabled?('tenders')
      end

      def procurement_assignment_enabled?(project, project_id_value)
        key = ProjectRuleSettings::PROCUREMENT_ASSIGNMENT_KEY
        return false unless ProjectRuleSettings.enabled?(project_id_value, key)

        rule = MANIFEST.find { |entry| entry.fetch('key') == key }
        path = rule.fetch('events').fetch('before_save')
        topic = script_topic(rule, path)
        project.module_enabled?(TOPIC_MODULES.fetch(topic).to_s) && script_enabled?(rule, path)
      end

      def project_id(object)
        return object.project_id.to_i if object.respond_to?(:project_id) && object.project_id
        return (object.project&.id || 0).to_i if object.respond_to?(:project)

        if object.respond_to?(:container)
          container = object.container
          return (container&.project&.id || 0).to_i
        end

        0
      end
    end
  end
end
