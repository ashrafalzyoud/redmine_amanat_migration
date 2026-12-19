# frozen_string_literal: true

legacy_rules_plugin = Rails.root.join('plugins', 'redmine_my_rules')
raise "Remove plugins/redmine_my_rules; its rules are integrated into redmine_amanat_migration" if File.directory?(legacy_rules_plugin)

require_relative 'lib/redmine_amanat_migration/field_ids'
require_relative 'lib/redmine_amanat_migration/run_index'
require_relative 'lib/redmine_amanat_migration/configuration'
require_relative 'lib/redmine_amanat_migration/budget_line_catalog'
require_relative 'lib/redmine_amanat_migration/project_groups'
require_relative 'lib/redmine_amanat_migration/project_dashboard'
require_relative 'lib/redmine_amanat_migration/post_migration_refresh'
require_relative 'lib/redmine_amanat_migration/financial_reports'
require_relative 'lib/redmine_amanat_migration/position_summary'
require_relative 'lib/redmine_amanat_migration/planner'
require_relative 'lib/redmine_amanat_migration/item_transformation'
require_relative 'lib/redmine_amanat_migration/reversal'
require_relative 'lib/redmine_amanat_migration/engine'
require_relative 'lib/redmine_amanat_migration/numbering_form'
require_relative 'lib/redmine_amanat_migration/hooks'
require_relative 'lib/redmine_amanat_migration/journal_writer'
require_relative 'lib/redmine_amanat_migration/issue_patch'
require_relative 'lib/redmine_amanat_migration/numbering_inheritance'
require_relative 'lib/redmine_amanat_migration/issues_controller_patch'
require_relative 'lib/redmine_my_rules'

# Preserve the Amanat model/controller interception and install it only once.
unless IssuesController.ancestors.include?(RedmineAmanatMigration::IssuesControllerPatch)
  IssuesController.prepend RedmineAmanatMigration::IssuesControllerPatch
end

Rails.application.config.after_initialize do
  RedmineAmanatMigration::FieldIds.migrate_legacy_financial_settings_safely!
end
unless Issue.ancestors.include?(RedmineAmanatMigration::IssuePatch)
  Issue.prepend RedmineAmanatMigration::IssuePatch
  Issue.validate :validate_amanat_required_numbers
end

Rails.logger.info("[redmine_amanat_migration][boot] integrated_plugin_loaded amanat=0.14.0.beta51 my_rules=#{RedmineMyRules::BUILD_VERSION}")

Redmine::Plugin.register :redmine_amanat_migration do
  name 'Redmine Amanat + My Rules'
  author 'Nader Al-Smadi, Hussien Daradkeh & Ashraf Alzyoud'
  description 'Unified Amanat migration and project-selectable workflow rules.'
  version '0.14.0.beta51'
  requires_redmine version_or_higher: '5.0.0'

  settings default: {
    'item_financial_rules' => {}, 'additional_financial_field_ids' => '',
    'advanced_item_filters' => '0', 'allow_nested_tenders' => '0',
    'item_tracker_id' => '', 'tender_tracker_id' => '',
    'item_kind_custom_field_id' => '', 'item_kind_value' => '',
    'company_tracker_id' => '', 'payment_tracker_id' => '',
    'item_migrated_status_id' => '',
    'company_fully_paid_status_id' => '', 'closed_payment_status_ids' => '',
    'financial_delta_updates' => '0', 'deadlock_retry' => '0', 'budget_position_lock' => '0', 'budget_read_committed' => '0', 'cached_budget_validation' => '0', 'selective_financial_refresh' => '0', 'duplicate_rule_policy' => 'warn', 'alert_remaining_below' => '0', 'alert_savings_below' => '0', 'alert_remaining_percent_below' => '', 'performance_monitor' => '0', 'slow_query_ms' => '200', 'fiscal_year_start_month' => '1', 'performance_alert_ms' => '0', 'workflow_script_topics' => {}, 'workflow_script_enabled' => {},
    'admin_only' => '0', 'enabled' => '0', 'copy_watchers' => '1',
    'extra_issue_link_tables' => '', 'max_tree_nodes' => '10000',
    'amanat_work_type_mode' => 'tracker',
    'amanat_work_type_field_id' => '', 'amanat_work_type_value' => '',
    'amanat_target_tracker_id' => '', 'amanat_budget_field_id' => '', 'amanat_budget_value' => '',
    'amanat_decision_field_id' => '', 'amanat_general_field_id' => '', 'amanat_sub_field_id' => '',
    'amanat_commitment_field_id' => '', 'amanat_savings_field_id' => '295',
    'field_id_budget_class' => '539',
    'field_id_number_general' => '536', 'field_id_number_sub' => '537',
    'field_id_number_commitment' => '418'
  }, partial: 'settings/redmine_amanat_migration'

  menu :admin_menu, :amanat_command_center, { controller: 'amanat_command_center', action: 'index' }, caption: 'مركز القيادة المالية'
  # Also on the main top menu, for administrators and for roles granted the
  # global "view command center" permission (read-only, own projects only).
  permission :view_amanat_command_center, { amanat_command_center: %i[index guide] }, global: true, read: true
  menu :top_menu, :amanat_command_center, { controller: 'amanat_command_center', action: 'index' },
       caption: 'مركز القيادة المالية',
       if: proc { User.current.logged? && (User.current.admin? || User.current.allowed_to?(:view_amanat_command_center, nil, global: true)) }
  project_module :amanat_migration do
    permission :view_amanat_migration_dashboard,
               { amanat_migrations: %i[project_entry project_dashboard project_financial project_financial_alerts project_statistics project_budget_links project_annual_reserves refresh_position refresh_all_positions] }, require: :member
    permission :perform_amanat_migration,
               { amanat_migrations: %i[project_items project_history position_detail preview select_destination preview_selection create refresh_position refresh_work_item] }, require: :member
  end
  project_module :tenders do
    permission :manage_tender_rules, { my_rules: %i[edit update] }
  end
  project_module :advances do
    permission :manage_advance_rules, { my_rules: %i[edit update] }
  end
  project_module :procurement do
    permission :manage_procurement_rules, { my_rules: %i[edit update] }
  end
  project_module :direct_purchase do
    permission :manage_direct_purchase_rules, { my_rules: %i[edit update] }
  end
  project_module :shared_rules do
    permission :manage_shared_rules, { my_rules: %i[edit update] }
  end

  menu :project_menu, :my_workflow_rules,
       { controller: 'my_rules/project_rules', action: 'edit' },
       caption: 'شروط سير العمل',
       param: :project_id,
       if: proc { |project| %w[tenders advances direct_purchase procurement shared_rules].any? { |name| project.module_enabled?(name) } && User.current.allowed_to?(:manage_project, project) }
  menu :project_menu, :project_amanat_migration,
       { controller: 'amanat_migrations', action: 'project_entry' },
       caption: :project_module_amanat_migration,
       param: :project_id,
       if: proc { |project| project.module_enabled?('amanat_migration') && (User.current.allowed_to?(:view_amanat_migration_dashboard, project) || User.current.allowed_to?(:perform_amanat_migration, project)) }
end
