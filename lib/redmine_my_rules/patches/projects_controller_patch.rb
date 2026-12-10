# frozen_string_literal: true

module RedmineMyRules
  module Patches
    module ProjectsControllerPatch
      def self.included(base)
        base.before_action :redmine_my_rules_prepare_project_settings_tab, only: :settings
        Rails.logger.info("[redmine_my_rules][callbacks] attached controller=ProjectsController version=#{RedmineMyRules::BUILD_VERSION}")
      end

      private

      def redmine_my_rules_prepare_project_settings_tab
        return unless params[:tab].to_s == 'redmine_my_rules'

        MyRules::ProjectRulesController.page_data(@project).each do |name, value|
          instance_variable_set("@#{name}", value)
        end
        Rails.logger.debug("[redmine_my_rules][project_settings] settings_tab_rendered project_id=#{@project.id} tenders_enabled=#{@project.module_enabled?('tenders')} selected_rules=#{@selected_keys.inspect}")
      rescue StandardError => e
        Rails.logger.error("[redmine_my_rules][project_settings] settings_tab_failed project_id=#{@project&.id} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).first(8).join(' | ')}")
        flash.now[:error] = 'تعذر تحميل إعدادات شروط سير العمل. راجع سجل Redmine وابحث عن [redmine_my_rules][project_settings].'
      end
    end
  end
end
