# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Dry run on a real issue. Everything happens in a transaction that is always
    # rolled back, so nothing is saved: the result shows the errors the rules
    # would raise and the custom-field values they would change.
    #
    # event:
    #   before_save  (default) the before_save rules only
    #   after_save   the after_save rules only (against the current stored state)
    #   full_save    a real issue.save: before rules, the save, after rules and the
    #                financial refresh (position 184 / reserve 212), then rollback
    # only_rule: run a single rule (its key or exact name) instead of all of them.
    # changes: { custom_field_id => new value } to try.
    module RuleSimulator
      EVENTS = %w[before_save after_save full_save].freeze
      Outcome = Struct.new(:ok, :errors, :changes, :rules_run, :message, :details, keyword_init: true) do
        def initialize(message: nil, details: nil, **rest)
          super(message: message, details: details, **rest)
        end
      end

      def self.diff(before, after)
        (before.keys | after.keys).sort.filter_map do |id|
          next if before[id].to_s == after[id].to_s

          { field_id: id, before: before[id].to_s, after: after[id].to_s }
        end
      end

      def self.snapshot(issue)
        issue.custom_field_values.each_with_object({}) { |cv, out| out[cv.custom_field.id] = cv.value }
      end

      def self.run_event(issue, event, only_rule)
        if event == 'full_save'
          ok = issue.save
          [ok, issue.instance_variable_get(TenderFinancialRefresh::RESULT_IVAR)]
        else
          [WorkflowRunner.call(issue, event, only: only_rule.presence), nil]
        end
      end

      def self.call(issue_id:, changes: {}, event: 'before_save', only_rule: nil)
        event = event.to_s
        raise ArgumentError, "unknown event #{event.inspect}" unless EVENTS.include?(event)

        outcome = nil
        Issue.transaction do
          issue = Issue.find(issue_id)
          issue.custom_field_values = changes.to_h.transform_keys(&:to_s) unless changes.blank?
          before = snapshot(issue)
          ok, result = run_event(issue, event, only_rule)
          outcome = Outcome.new(ok: ok && issue.errors.empty?, errors: issue.errors.full_messages,
                                changes: diff(before, snapshot(issue)),
                                rules_run: issue.instance_variable_get(:@redmine_my_rules_last_run_count).to_i,
                                message: result && result[:message], details: result && result[:details])
          raise ActiveRecord::Rollback
        end
        outcome
      end
    end
  end
end
