# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Dry run of the before_save rules on a real issue. Everything happens in a
    # transaction that is always rolled back, so nothing is saved: the result
    # shows the errors the rules would raise and the custom-field values they
    # would change. changes: { custom_field_id => new value } to try.
    module RuleSimulator
      Outcome = Struct.new(:ok, :errors, :changes, :rules_run, keyword_init: true)

      def self.diff(before, after)
        (before.keys | after.keys).sort.filter_map do |id|
          next if before[id].to_s == after[id].to_s

          { field_id: id, before: before[id].to_s, after: after[id].to_s }
        end
      end

      def self.snapshot(issue)
        issue.custom_field_values.each_with_object({}) { |cv, out| out[cv.custom_field.id] = cv.value }
      end

      def self.call(issue_id:, changes: {}, event: 'before_save')
        outcome = nil
        Issue.transaction do
          issue = Issue.find(issue_id)
          issue.custom_field_values = changes.to_h.transform_keys(&:to_s) unless changes.blank?
          before = snapshot(issue)
          ok = WorkflowRunner.call(issue, event)
          outcome = Outcome.new(ok: ok && issue.errors.empty?, errors: issue.errors.full_messages,
                                changes: diff(before, snapshot(issue)),
                                rules_run: issue.instance_variable_get(:@redmine_my_rules_last_run_count).to_i)
          raise ActiveRecord::Rollback
        end
        outcome
      end
    end
  end
end
