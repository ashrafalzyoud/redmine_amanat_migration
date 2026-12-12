# frozen_string_literal: true

require 'yaml'
require_relative 'redmine_my_rules/configuration'
require_relative 'redmine_my_rules/project_rule_settings'
require_relative 'redmine_my_rules/services/custom_value_sum'
require_relative 'redmine_my_rules/services/issue_tree'
require_relative 'redmine_my_rules/services/financial_math'
require_relative 'redmine_my_rules/services/advance_receipt_check'
require_relative 'redmine_my_rules/services/deadlock_retry'
require_relative 'redmine_my_rules/services/isolation_guard'
require_relative 'redmine_my_rules/services/rollup_change'
require_relative 'redmine_my_rules/services/financial_position_calculator'
require_relative 'redmine_my_rules/services/tender_financial_refresh'
require_relative 'redmine_my_rules/rules/hierarchy/tender_hierarchy'
require_relative 'redmine_my_rules/rules/rollups/advance_receipt_rollup'
require_relative 'redmine_my_rules/rules/rollups/financial_rollups'
require_relative 'redmine_my_rules/services/budget_balance'
require_relative 'redmine_my_rules/services/financial_delta'
require_relative 'redmine_my_rules/services/performance_monitor'
require_relative 'redmine_my_rules/services/rule_analysis'
require_relative 'redmine_my_rules/services/rule_settings_transfer'
require_relative 'redmine_my_rules/workflow_runner'
require_relative 'redmine_my_rules/services/duplicate_rule_check'
require_relative 'redmine_my_rules/services/rule_simulator'
require_relative 'redmine_my_rules/services/position_audit'
require_relative 'redmine_my_rules/services/item_rebuild'
require_relative 'redmine_my_rules/patches/issue_patch'
require_relative 'redmine_my_rules/patches/workflow_patch'
require_relative 'redmine_my_rules/patches/issues_controller_patch'
require_relative 'redmine_my_rules/patches/projects_controller_patch'
require_relative 'redmine_my_rules/patches/projects_helper_patch'

module RedmineMyRules
  BUILD_VERSION = '0.14.0.beta29-20261212'
  WORKFLOW_SUPPRESSION_KEY = :redmine_my_rules_workflow_suppressed

  # Temporarily suppress all My Rules callbacks within one synchronous
  # migration operation, including callbacks fired on separately loaded
  # ancestor Issue instances during Redmine's parent recalculation.
  def self.workflows_suppressed?
    Thread.current[WORKFLOW_SUPPRESSION_KEY] == true
  end

  def self.with_workflows_suppressed
    previous = Thread.current[WORKFLOW_SUPPRESSION_KEY]
    Thread.current[WORKFLOW_SUPPRESSION_KEY] = true
    yield
  ensure
    Thread.current[WORKFLOW_SUPPRESSION_KEY] = previous
  end

  def self.install_patches!
    issue_model = Object.const_get('Issue')
    issue_model.include Patches::IssuePatch unless issue_model < Patches::IssuePatch
    issue_model.include Patches::WorkflowPatch unless issue_model < Patches::WorkflowPatch
    issue_model.prepend Patches::IssueCallbacksPatch unless issue_model < Patches::IssueCallbacksPatch

    { 'Attachment' => Patches::WorkflowPatch,
      'Invoice' => Patches::WorkflowPatch,
      'Contact' => Patches::WorkflowPatch }.each do |model_name, patch|
      next unless Object.const_defined?(model_name)

      model = Object.const_get(model_name)
      model.include patch unless model < patch
    end

    %w[Invoice Contact].each do |model_name|
      unless Object.const_defined?(model_name)
        Rails.logger.warn("[redmine_my_rules][boot] #{model_name} model unavailable; its workflows will not run")
      end
    end

    require_dependency 'issues_controller' unless Object.const_defined?('IssuesController')
    controller = Object.const_get('IssuesController')
    controller.include Patches::IssuesControllerPatch unless controller < Patches::IssuesControllerPatch

    require_dependency 'projects_controller' unless Object.const_defined?('ProjectsController')
    projects_controller = Object.const_get('ProjectsController')
    projects_controller.include Patches::ProjectsControllerPatch unless projects_controller < Patches::ProjectsControllerPatch

    require_dependency 'projects_helper' unless Object.const_defined?('ProjectsHelper')
    projects_helper = Object.const_get('ProjectsHelper')
    projects_helper.prepend Patches::ProjectsHelperPatch unless projects_helper < Patches::ProjectsHelperPatch

    Rails.logger.info("[redmine_my_rules][boot] callbacks_ready version=#{BUILD_VERSION} model=Issue controller=IssuesController,ProjectsController helper=ProjectsHelper")
  rescue StandardError => e
    Rails.logger.error("[redmine_my_rules][boot] patch_install_failed version=#{BUILD_VERSION} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).first(12).join(' | ')}")
    raise
  end

  # `to_prepare` can be registered after the Rails reloader's first prepare
  # phase on some Redmine/plugin load orders. Retry after initialization too;
  # install_patches! guards each inclusion so this cannot duplicate callbacks.
  def self.install_patches_safely!(phase)
    install_patches!
    true
  rescue StandardError => e
    Rails.logger.warn("[redmine_my_rules][boot] patch_install_deferred phase=#{phase} class=#{e.class} message=#{e.message.inspect}")
    false
  end
end

Rails.configuration.to_prepare do
  RedmineMyRules.install_patches_safely!('to_prepare')
end

# Retry callback installation after the application is initialized. The guards
# in install_patches! make this safe when to_prepare already ran.
Rails.application.config.after_initialize do
  RedmineMyRules.install_patches_safely!('after_initialize')
  RedmineMyRules::Services::DuplicateRuleCheck.warn_once
  RedmineMyRules::ProjectRuleSettings.migrate_legacy_data_safely!
  RedmineMyRules::Configuration.migrate_legacy_settings_safely!
end
