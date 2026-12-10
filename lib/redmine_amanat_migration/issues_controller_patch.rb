# frozen_string_literal: true
require_relative 'save_feedback'

module RedmineAmanatMigration
  # Wraps Redmine's issue Save (IssuesController#update, i.e. the user's
  # "تثبيت" button, including REST API updates). This is the ONLY place that
  # propagates numbers to companies/payments and seals the reversal baseline.
  #
  # Ordinary issues take the first line and return straight to Redmine's own
  # method: no query, no transaction, no behavioural change.
  module IssuesControllerPatch
    private

    def save_issue_with_child_records(*args, **kwargs, &block)
      return super unless RedmineAmanatMigration::RunIndex.migrated?(@issue)

      save_migrated_amanat_issue { super }
    end

    def save_migrated_amanat_issue
      # Outer transaction encloses BOTH the stock Redmine Save and the direct
      # numbering propagation; any propagation failure rolls back both, so a
      # failure is an inline validation error, never a half-saved issue.
      saved = Issue.transaction do
        ids = RedmineAmanatMigration::RunIndex.numbering_fields(@issue.id)
        before = RedmineAmanatMigration::NumberingInheritance.stored_numbers(@issue.id, ids: ids)
        safe_to_seal = RedmineAmanatMigration::Reversal.initial_save_safe?(@issue)
        result = SaveFeedback.allow_save { yield }
        raise ActiveRecord::Rollback unless result && @issue.errors.empty?

        outcome = RedmineAmanatMigration::NumberingInheritance.sync!(issue: @issue, user: User.current,
                                                                     previous: before)
        # Seal the rollback baseline only after the actual Save and all
        # child/grandchild numbering writes completed successfully.
        if safe_to_seal
          RedmineAmanatMigration::Reversal.seal_after_initial_save!(issue: @issue, user: User.current)
        end
        if outcome && defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger
          Rails.logger.info("[amanat_migration] controller SAVE inheritance: " \
                            "new_item=#{outcome[:issue_id]} scenario=#{outcome[:scenario]} " \
                            "companies=#{outcome[:companies]} payments=#{outcome[:payments]} " \
                            "changed=#{outcome[:changed]}")
        end
        result
      end
      return saved if saved

      @issue.errors.add(:base, I18n.t(:amanat_save_rejected_without_details)) if @issue.errors.empty?
      false
    rescue ActiveRecord::StaleObjectError
      raise
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
      @issue.errors.add(:base, I18n.t(:amanat_flash_busy))
      false
    rescue RedmineAmanatMigration::Error => e
      @issue.errors.add(:base, I18n.t(:amanat_numbering_failed, message: e.message))
      false
    rescue StandardError => e
      reference = request.request_id
      SaveFeedback.report_unexpected(e, operation: 'numbering', reference: reference)
      @issue.errors.add(:base, I18n.t(:amanat_unexpected_problem, reference: reference)) if @issue.errors.empty?
      false
    end
  end
end
