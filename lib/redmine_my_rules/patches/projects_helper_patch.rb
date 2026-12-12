# frozen_string_literal: true

module RedmineMyRules
  module Patches
    module ProjectsHelperPatch
      def project_settings_tabs
        tabs = super
        project = instance_variable_get(:@project)
        return tabs unless project
        return tabs unless User.current.allowed_to?(:manage_project, project)

        enabled = %w[tenders advances direct_purchase procurement shared_rules].any? do |module_name|
          project.module_enabled?(module_name)
        end
        return tabs unless enabled
        return tabs if tabs.any? { |tab| tab[:name] == 'redmine_my_rules' }

        tabs << {
          name: 'redmine_my_rules',
          action: :manage_project,
          partial: 'my_rules/project_rules/settings_tab',
          label: 'شروط سير العمل',
          url: { tab: 'redmine_my_rules' }
        }
        Rails.logger.debug("[redmine_my_rules][project_settings] tab_added project_id=#{project.id} modules=#{%w[tenders advances direct_purchase procurement shared_rules].select { |name| project.module_enabled?(name) }.inspect}")
        tabs
      end
    end
  end
end
