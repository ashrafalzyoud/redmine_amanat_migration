# frozen_string_literal: true

RedmineApp::Application.routes.draw do
  get 'admin/amanat_migration/command_center', to: 'amanat_command_center#index', as: :amanat_command_center
  get 'admin/amanat_migration/command_center/guide', to: 'amanat_command_center#guide', as: :amanat_command_center_guide
  get 'admin/amanat_migration/performance', to: 'amanat_performance#index', as: :amanat_performance
  post 'admin/amanat_migration/performance/snapshot', to: 'amanat_performance#snapshot', as: :amanat_performance_snapshot
  get 'admin/amanat_migration/financial_control', to: 'amanat_financial_control#index', as: :amanat_financial_control
  get 'admin/amanat_migration/followups', to: 'amanat_followups#index', as: :amanat_followups
  post 'admin/amanat_migration/followups/:id/retry', to: 'amanat_followups#retry_refresh', as: :retry_amanat_followup
  get 'admin/amanat_migration/audit', to: 'amanat_position_audit#index', as: :amanat_position_audit
  get 'admin/amanat_migration/reconcile', to: 'amanat_position_audit#reconcile', as: :amanat_reconcile
  get 'admin/amanat_migration/trace', to: 'amanat_financial_trace#index', as: :amanat_financial_trace
  # Administrator workflow-rules manager
  get 'admin/amanat_migration/rules', to: 'my_rules/rules_manager#index', as: :amanat_rules_manager
  post 'admin/amanat_migration/rules/order', to: 'my_rules/rules_manager#save_order', as: :amanat_rules_order
  get 'admin/amanat_migration/rules/export', to: 'my_rules/rules_manager#export', as: :amanat_rules_export
  post 'admin/amanat_migration/rules/import', to: 'my_rules/rules_manager#import', as: :amanat_rules_import
  post 'admin/amanat_migration/rules/copy', to: 'my_rules/rules_manager#copy', as: :amanat_rules_copy
  post 'admin/amanat_migration/rules/rollback', to: 'my_rules/rules_manager#rollback', as: :amanat_rules_rollback
  post 'admin/amanat_migration/rules/simulate', to: 'my_rules/rules_manager#simulate', as: :amanat_rules_simulate

  get 'admin/amanat_migration/workflow_script', to: 'my_rules/workflow_scripts#show', as: :amanat_workflow_script
  post 'admin/amanat_migration/workflow_script', to: 'my_rules/workflow_scripts#update'

  # Project-level Amanat workspace
  get 'projects/:project_id/amanat_migration/entry',
      to: 'amanat_migrations#project_entry', as: :project_amanat_entry
  get 'projects/:project_id/amanat_migration',
      to: 'amanat_migrations#project_dashboard', as: :project_amanat_migration
  get 'projects/:project_id/amanat_migration/financial',
      to: 'amanat_migrations#project_financial', as: :project_amanat_financial
  get 'projects/:project_id/amanat_migration/financial_alerts',
      to: 'amanat_migrations#project_financial_alerts', as: :project_amanat_financial_alerts
  get 'projects/:project_id/amanat_migration/statistics',
      to: 'amanat_migrations#project_statistics', as: :project_amanat_statistics
  get 'projects/:project_id/amanat_migration/budget_links',
      to: 'amanat_migrations#project_budget_links', as: :project_amanat_budget_links
  get 'projects/:project_id/amanat_migration/annual_reserves',
      to: 'amanat_migrations#project_annual_reserves', as: :project_amanat_annual_reserves
  get 'projects/:project_id/amanat_migration/items',
      to: 'amanat_migrations#project_items', as: :project_amanat_items
  get 'projects/:project_id/amanat_migration/history',
      to: 'amanat_migrations#project_history', as: :project_amanat_history
  post 'projects/:project_id/amanat_migration/refresh_positions',
       to: 'amanat_position_summary#refresh_positions', as: :refresh_project_amanat_position_summaries
  get 'projects/:project_id/amanat_migration/positions/:position_id/summary',
      to: 'amanat_position_summary#index', as: :project_amanat_position_summary
  post 'projects/:project_id/amanat_migration/positions/:position_id/summary/items/:item_id/refresh',
       to: 'amanat_position_summary#refresh', as: :refresh_project_amanat_position_summary_item
  get 'projects/:project_id/amanat_migration/positions/:position_id',
      to: 'amanat_migrations#position_detail', as: :project_amanat_position
  post 'projects/:project_id/amanat_migration/positions/:position_id/refresh',
       to: 'amanat_migrations#refresh_position', as: :refresh_project_amanat_position
  post 'projects/:project_id/amanat_migration/refresh_all',
       to: 'amanat_migrations#refresh_all_positions', as: :refresh_project_amanat_positions
  post 'projects/:project_id/amanat_migration/issues/:issue_id/refresh',
       to: 'amanat_migrations#refresh_work_item', as: :refresh_project_amanat_work_item

  # Read-only financial reports
  %w[health forecast comparison planning closing timeline].each do |report|
    get "projects/:project_id/amanat_migration/reports/#{report}",
        to: "amanat_financial_reports##{report}", as: :"project_amanat_#{report}"
  end

  # Amanat migration and audit
  get 'issues/:issue_id/amanat_migration/destination',
      to: 'amanat_migrations#select_destination', as: :select_issue_amanat_destination
  get 'issues/:issue_id/amanat_migration',
      to: 'amanat_migrations#preview', as: :issue_amanat_migration
  post 'issues/:issue_id/amanat_migration/preview',
       to: 'amanat_migrations#preview_selection', as: :preview_selected_issue_amanat_migration
  post 'issues/:issue_id/amanat_migration',
       to: 'amanat_migrations#create', as: :create_issue_amanat_migration
  get 'admin/amanat_migration/runs',
      to: 'amanat_migrations#audit_index', as: :amanat_migration_audit
  get 'admin/amanat_migration/runs/:id',
      to: 'amanat_migrations#audit_show', as: :amanat_migration_audit_run
  post 'admin/amanat_migration/runs/:id/reverse',
       to: 'amanat_migrations#reverse', as: :reverse_amanat_migration_run

  # Project-level workflow selection
  get 'projects/:project_id/my_rules',
      to: 'my_rules/project_rules#edit', as: :project_my_rules
  put 'projects/:project_id/my_rules',
      to: 'my_rules/project_rules#update'
end
