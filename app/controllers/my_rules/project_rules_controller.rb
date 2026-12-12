# frozen_string_literal: true

module MyRules
  class ProjectRulesController < ApplicationController
    def self.page_data(project)
      workflows = RedmineMyRules::WorkflowRunner::MANIFEST
      selected_keys = RedmineMyRules::ProjectRuleSettings.selected_keys(project.id)
      topic_labels = {
        'tenders' => 'العطاءات',
        'advances' => 'السلف',
        'direct_purchase' => 'الشراء المباشر',
        'procurement' => 'المشتريات',
        'shared' => 'المشترك'
      }
      grouped_workflows = workflows.group_by do |workflow|
        first_path = workflow.fetch('events', {}).values.first
        first_path ? RedmineMyRules::WorkflowRunner.script_topic(workflow, first_path) : workflow.fetch('topic', 'shared')
      end

      {
        workflows: workflows,
        selected_keys: selected_keys,
        topic_labels: topic_labels,
        grouped_workflows: grouped_workflows
      }
    end

    before_action :find_project
    before_action :authorize_project_management

    def edit
      self.class.page_data(@project).each do |name, value|
        instance_variable_set("@#{name}", value)
      end
      Rails.logger.info("[redmine_my_rules][project_settings] opened project_id=#{@project.id} tenders_enabled=#{@project.module_enabled?('tenders')} selected_rules=#{@selected_keys.inspect}")
    end

    def update
      valid_keys = RedmineMyRules::WorkflowRunner::MANIFEST
                   .reject { |workflow| workflow.fetch('observable') == 'contact' }
                   .map { |workflow| workflow.fetch('key') }
      selected_keys = Array(params[:workflow_keys]).map(&:to_s) & valid_keys
      RedmineMyRules::ProjectRuleSettings.save(@project.id, selected_keys, user_id: User.current.id, note: 'تعديل من إعدادات المشروع')
      Rails.logger.info("[redmine_my_rules][project_settings] saved project_id=#{@project.id} tenders_enabled=#{@project.module_enabled?('tenders')} selected_rules=#{selected_keys.inspect}")
      flash[:notice] = 'تم حفظ شروط سير العمل لهذا المشروع.'
      redirect_to settings_project_path(@project, tab: 'redmine_my_rules')
    end

    private

    def find_project
      @project = Project.find(params[:project_id])
    rescue ActiveRecord::RecordNotFound
      render_404
    end

    def authorize_project_management
      modules = %w[tenders advances direct_purchase procurement shared_rules]
      module_enabled = modules.any? { |name| @project.module_enabled?(name) }
      render_403 unless module_enabled && User.current.allowed_to?(:manage_project, @project)
    end
  end
end
