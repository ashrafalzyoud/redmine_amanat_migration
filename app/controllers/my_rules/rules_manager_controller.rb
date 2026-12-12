# frozen_string_literal: true
require 'json'

module MyRules
  # Administrator workspace for workflow rules: search and filter, execution
  # order, field triggers, conflicts, relationship map, simulation, export /
  # import, copy and compare between projects, version history with rollback.
  class RulesManagerController < ApplicationController
    before_action :require_admin
    MAX_IMPORT_BYTES = 1_048_576
    Transfer = RedmineMyRules::Services::RuleSettingsTransfer
    Analysis = RedmineMyRules::Services::RuleAnalysis
    Settings = RedmineMyRules::ProjectRuleSettings

    def index
      runner = RedmineMyRules::WorkflowRunner
      @infos = all_infos
      @project = Project.find_by(id: params[:project_id].to_i)
      enabled = @project ? Settings.selected_keys(@project.id) : nil
      @shown = Analysis.filter(@infos, text: params[:q], event: params[:event], field: params[:field],
                               tracker: params[:tracker], enabled_keys: params[:only_enabled] == '1' ? enabled : nil)
      @enabled_keys = enabled
      @order = Settings.rule_order
      @options = Settings.rule_options
      scope = enabled ? @infos.select { |i| enabled.include?(i.key) && script_on?(i) } : []
      @conflicts = Analysis.conflicts(effective_order(scope))
      @map = Analysis.relationship_map(scope)
      @projects = Project.order(:name).pluck(:name, :id)
      @history = @project ? Transfer.history(Settings.data, @project.id) : []
      @manifest_names = RedmineMyRules::WorkflowRunner::MANIFEST.to_h { |w| [w.fetch('key'), w.fetch('name')] }
      return unless params[:compare_with].present? && @project

      other = Project.find_by(id: params[:compare_with].to_i)
      @compare_project = other
      @compare = Transfer.compare(Settings.selected_keys(@project.id), Settings.selected_keys(other.id)) if other
    end

    # Only the submitted (possibly filtered) rules change; others keep their
    # stored order and trigger. A blank value clears the setting.
    def save_order
      submitted = params[:rules] ? params[:rules].to_unsafe_h : {}
      order = Settings.rule_order.transform_keys(&:to_s)
      data = Settings.data
      submitted.each do |key, row|
        next unless valid_keys.include?(key.to_s)

        row = row.to_h
        if row['order'].to_s.strip.empty?
          order.delete(key.to_s)
        else
          order[key.to_s] = row['order']
        end
        data = Transfer.set_trigger(data, key, row['trigger'].to_s.scan(/\d+/), valid_keys: valid_keys)
      end
      data = Transfer.set_order(data, order, valid_keys: valid_keys)
      Settings.replace_data(data)
      flash[:notice] = 'تم حفظ ترتيب التنفيذ وشروط الحقول.'
      redirect_to amanat_rules_manager_path(project_id: params[:project_id])
    end

    def export
      project_ids = params[:project_id].present? ? [params[:project_id].to_i] : nil
      json = Transfer.export(Settings.data, valid_keys: valid_keys, project_ids: project_ids)
      send_data json, type: 'application/json', filename: "amanat-rules-#{Date.today.iso8601}.json"
    end

    # Without apply=1 the file is only checked and its effect is shown.
    def import
      file = params[:file]
      return redirect_with('اختر ملفاً') unless file.respond_to?(:read)
      return redirect_with('الملف كبير جداً') if file.size.to_i > MAX_IMPORT_BYTES

      mode = params[:mode] == 'replace' ? :replace : :merge
      result = Transfer.import(Settings.data, file.read, valid_keys: valid_keys, mode: mode)
      if params[:apply] == '1'
        history_base = Transfer.deep_copy(Settings.data)
        result.applied.each { |id| Transfer.record_history(history_base, id, result.data['project_rules'][id], user_id: User.current.id, note: 'استيراد') }
        result.data['rule_history'] = history_base['rule_history']
        Settings.replace_data(result.data)
        redirect_with("تم استيراد #{result.applied.size} مشروع", ignored: result.ignored)
      else
        redirect_with("معاينة: #{result.applied.size} مشروع سيتأثر؛ القواعد المتجاهلة: #{result.ignored.size}. أعد الرفع مع «تطبيق».")
      end
    rescue ArgumentError => e
      redirect_with(e.message, error: true)
    end

    def copy
      targets = Array(params[:to]).map(&:to_i).reject(&:zero?)
      data = Transfer.copy(Settings.data, from: params[:from].to_i, to: targets, user_id: User.current.id, valid_keys: valid_keys)
      Settings.replace_data(data)
      redirect_with("تم النسخ إلى #{targets.size} مشروع")
    rescue ArgumentError => e
      redirect_with(e.message, error: true)
    end

    def rollback
      data = Transfer.rollback(Settings.data, params[:project_id].to_i, params[:index], user_id: User.current.id)
      Settings.replace_data(data)
      redirect_with('تم التراجع')
    rescue ArgumentError => e
      redirect_with(e.message, error: true)
    end

    # Rolled-back dry run; see RuleSimulator.
    def simulate
      changes = params[:field_id].present? ? { params[:field_id].to_i => params[:value].to_s } : {}
      event = RedmineMyRules::Services::RuleSimulator::EVENTS.include?(params[:event].to_s) ? params[:event].to_s : 'before_save'
      only_rule = valid_keys.include?(params[:only_rule].to_s) ? params[:only_rule].to_s : nil
      @outcome = RedmineMyRules::Services::RuleSimulator.call(issue_id: params[:issue_id].to_i, changes: changes,
                                                              event: event, only_rule: only_rule)
      @issue_id = params[:issue_id].to_i
      @event = event
      @only_rule = only_rule
    rescue ActiveRecord::RecordNotFound
      redirect_with('لا يوجد بند بهذا الرقم', error: true)
    end

    private

    def valid_keys
      RedmineMyRules::WorkflowRunner::MANIFEST.map { |w| w.fetch('key') }
    end

    def redirect_with(message, error: false, ignored: [])
      flash[error ? :error : :notice] = ignored.any? ? "#{message} (متجاهلة: #{ignored.join(', ')})" : message
      redirect_to amanat_rules_manager_path(project_id: params[:project_id])
    end

    def all_infos
      runner = RedmineMyRules::WorkflowRunner
      overrides = runner.script_overrides
      Analysis.infos(runner::MANIFEST,
                     read_source: ->(path) { runner.effective_source(path, overrides: overrides) },
                     topic_for: ->(workflow, path) { runner.script_topic(workflow, path) })
    end

    def script_on?(info)
      runner = RedmineMyRules::WorkflowRunner
      workflow = runner::MANIFEST.find { |w| w.fetch('key') == info.key }
      path = workflow.fetch('events')[info.event]
      runner.script_enabled?(workflow, path)
    end

    # Execution order as the runner applies it: manifest order, then overrides.
    def effective_order(infos)
      order = Settings.rule_order
      infos.each_with_index.sort_by { |i, idx| [i.event, order[i.key].to_i, i.position, i.sequence, idx] }.map(&:first)
    end
  end
end
