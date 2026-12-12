# frozen_string_literal: true
module RedmineAmanatMigration
  # View hooks only. Number propagation is done by IssuesControllerPatch (one
  # code path, inside the Save transaction).
  class Hooks < Redmine::Hook::ViewListener
    render_on :view_issues_show_details_bottom,
              partial: 'hooks/redmine_amanat_migration/action'

    render_on :view_issues_show_details_bottom,
              partial: 'hooks/redmine_amanat_migration/position_summary_link'

    # Only the new issue from a recorded Amanat migration receives the targeted
    # numbering form assistance; normal issue edit screens are untouched.
    render_on :view_issues_form_details_bottom,
              partial: 'hooks/redmine_amanat_migration/numbering_form'
  end
end
