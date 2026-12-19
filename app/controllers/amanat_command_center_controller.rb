# frozen_string_literal: true
require 'bigdecimal'
class AmanatCommandCenterController < ApplicationController
  # Administrators see everything. Other users need the global permission and
  # see only the projects where their role grants it. The sub-screens
  # (reconcile, audit, trace, rules...) stay administrator-only.
  PERMISSION = :view_amanat_command_center
  before_action :authorize_command_center

  def authorize_command_center
    return if User.current.admin?
    return deny_access unless User.current.logged? && User.current.allowed_to?(PERMISSION, nil, global: true)
  end
  private :authorize_command_center

  def index
    tracker = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
    # Active projects only: closed and archived projects are left out.
    scope = Issue.where(tracker_id: tracker, project_id: Project.where(status: Project::STATUS_ACTIVE).select(:id))
    scope = scope.where(project_id: Project.where(Project.allowed_to_condition(User.current, PERMISSION)).select(:id)) unless User.current.admin?
    load_project_filters
    scope = scope.where(project_id: @filtered_project_ids) if @filtered_project_ids
    load_multi_filters
    @multi_filters.each do |_param, _label, field_id, _options, selected|
      next if selected.empty?

      matching = CustomValue.where(customized_type: 'Issue', custom_field_id: field_id, value: selected).select(:customized_id)
      scope = scope.where(id: matching).or(scope.where(parent_id: matching))
    end
    @projects = Project.where(id: scope.select(:project_id)).order(:name).pluck(:name, :id)
    @project_id = params[:project_id].to_i
    @project_id = 0 unless @projects.any? { |_name, id| id == @project_id }
    scope = scope.where(project_id: @project_id) if @project_id.positive?
    @count = scope.count
    @negative = CustomValue.where(customized_type: 'Issue', customized_id: scope.select(:id), custom_field_id: 468)
                           .where("CAST(NULLIF(value, '') AS DECIMAL(20,3)) < 0").distinct.count(:customized_id)
    @totals = RedmineMyRules::Services::CustomValueSum.call_many(scope: scope, field_ids: [454, 456, 458, 459, 460, 468, 488])
    build_charts(scope)
    runner = RedmineMyRules::WorkflowRunner
    @rules = runner::MANIFEST.flat_map do |workflow|
      workflow.fetch('events', {}).map do |event, path|
        source = runner::SCRIPT_SOURCES.fetch(File.join(runner::ROOT, path))
        fields = source.scan(/(?:custom_field_value|custom_value_for)\s*\(\s*(\d+)\s*\)/).flatten.map(&:to_i).uniq.sort
        [workflow.fetch('name'), event, runner.script_topic(workflow, path), runner.script_enabled?(workflow, path), fields]
      end
    end
    @shared_fields = @rules.flat_map(&:last).tally.select { |_id, count| count > 1 }

    @per_page = PER_PAGE_OPTIONS.include?(params[:per_page].to_i) ? params[:per_page].to_i : PER_PAGE_OPTIONS.first
    @total_pages = [(@count.to_f / @per_page).ceil, 1].max
    @page = params[:page].to_i.clamp(1, @total_pages)
    @rows = scope.includes(:project).order(:id).offset((@page - 1) * @per_page).limit(@per_page).to_a
    @keep = { project_id: @project_id, pf: @filters, per_page: @per_page }.merge(@multi_filters.to_h { |param, _l, _f, _o, selected| [param, selected] })
    @field_ids = [454, 456, 468, 448, 541, 536, 537]
    @values = CustomValue.where(customized_type: 'Issue', customized_id: @rows.map(&:id), custom_field_id: @field_ids)
                         .order(:id).group_by(&:customized_id).transform_values { |rows| rows.index_by(&:custom_field_id) }
    load_position_labels
    @position = @rows.find { |issue| issue.id == params[:position_id].to_i }
    raw = params[:amount].to_s
    @amount = BigDecimal(raw) if raw.match?(/\A\d{1,15}(\.\d{1,3})?\z/)
    if @position && @amount
      remaining = @values.fetch(@position.id, {}).fetch(468, nil)&.value.to_s
      @after = BigDecimal(remaining) - @amount if remaining.match?(/\A-?\d+(\.\d+)?\z/)
    end
  end

  PER_PAGE_OPTIONS = [25, 50, 100, 150, 200, 250, 300, 400, 500, 1000].freeze

  def guide; end

  # Project custom fields used to narrow the projects: managing department,
  # purchase class and project year. Each filter keeps the projects whose value
  # equals the chosen one; empty means all.
  PROJECT_FILTERS = { 542 => 'الإدارة المختصة', 561 => 'صنف الشراء', 570 => 'سنة المشروع' }.freeze

  def load_project_filters
    @filters = {}
    @filtered_project_ids = nil
    @filter_fields = PROJECT_FILTERS.map do |id, label|
      field = CustomField.find_by(id: id)
      [id, label, field ? Array(field.possible_values_options).map { |o| o.is_a?(Array) ? o : [o.to_s, o.to_s] } : []]
    end
    PROJECT_FILTERS.each_key do |id|
      value = params.dig(:pf, id.to_s).to_s
      next if value.empty?

      @filters[id.to_s] = value
      ids = CustomValue.where(customized_type: 'Project', custom_field_id: id, value: value).pluck(:customized_id)
      @filtered_project_ids = @filtered_project_ids ? (@filtered_project_ids & ids) : ids
    end
  end

  # Multi-choice filters on list fields. The value is read from the position
  # itself or from its annual reserve parent, whichever holds the field:
  # budget class (539), budget field (447), general number (536), sub number (537).
  MULTI_FILTERS = [[:bc, 'تصنيف بند الموازنة', 539], [:bf, 'حقل بند الموازنة', 447],
                   [:gn, 'رقم البند العام', 536], [:sn, 'رقم البند الفرعي', 537]].freeze

  def load_multi_filters
    fields = CustomField.where(id: MULTI_FILTERS.map(&:last)).index_by(&:id)
    @multi_filters = MULTI_FILTERS.map do |param, label, field_id|
      field = fields[field_id]
      options = field ? Array(field.possible_values_options).map { |o| o.is_a?(Array) ? o : [o.to_s, o.to_s] } : []
      allowed = options.map { |_text, value| value.to_s }
      [param, label, field_id, options, Array(params[param]).map(&:to_s).reject(&:empty?) & allowed]
    end
  end

  # Readable values for the position table: the reserve fields (budget field, year)
  # come from the position's annual reserve parent; list values show their label.
  RESERVE_FIELD_IDS = { budget_field: 447, year: 562 }.freeze

  def load_position_labels
    parent_ids = @rows.map(&:parent_id).compact.uniq
    reserve_values = CustomValue.where(customized_type: 'Issue', customized_id: parent_ids, custom_field_id: RESERVE_FIELD_IDS.values)
                                .pluck(:customized_id, :custom_field_id, :value)
                                .each_with_object(Hash.new { |h, k| h[k] = {} }) { |(id, field, value), h| h[id][field] = value }
    fields = IssueCustomField.where(id: RESERVE_FIELD_IDS.values + [448, 541, 536, 537]).index_by(&:id)
    trackers = Tracker.all.index_by(&:id)
    @labels = @rows.to_h do |issue|
      own = @values.fetch(issue.id, {})
      reserve = reserve_values.fetch(issue.parent_id, {})
      type_id = own[448]&.value.to_s.to_i
      type_name = trackers[type_id]&.name || option_label(fields[448], own[448]&.value)
      key = own[541]&.value.to_s
      [issue.id, {
        budget_field: option_label(fields[447], reserve[447]), year: option_label(fields[562], reserve[562]),
        general: option_label(fields[536], own[536]&.value), sub: option_label(fields[537], own[537]&.value),
        type: type_name, key: key.empty? || key == '0' ? nil : key
      }]
    end
  end

  def option_label(field, stored)
    value = stored.to_s
    return nil if value.empty?
    return value unless field.respond_to?(:possible_values_options)

    option = Array(field.possible_values_options).find { |entry| (entry.is_a?(Array) ? entry[1] : entry).to_s == value }
    option ? (option.is_a?(Array) ? option[0].to_s : option.to_s) : value
  rescue StandardError
    value
  end

  TOP_POSITIONS = 10
  PERCENT_LABELS = { 456 => 'المرصود', 458 => 'المحال', 459 => 'المسدد', 488 => 'المرفوع للتسديد' }.freeze

  # Chart data, all exact BigDecimal: each total as a share of the stored
  # allocation, and the positions that used most of their allocation.
  def build_charts(scope)
    allocation = @totals.fetch(454, BigDecimal('0'))
    @chart_bars = PERCENT_LABELS.map do |field_id, label|
      value = @totals.fetch(field_id, BigDecimal('0'))
      { label: label, value: value, percent: allocation.positive? ? (value / allocation * 100).round(1) : nil }
    end
    rows = CustomValue.where(customized_type: 'Issue', customized_id: scope.select(:id), custom_field_id: [454, 456])
                      .pluck(:customized_id, :custom_field_id, :value)
    by_issue = rows.each_with_object(Hash.new { |h, k| h[k] = {} }) { |(id, field, value), h| h[id][field] = chart_decimal(value) }
    ranked = by_issue.filter_map do |id, values|
      budget = values[454]
      next unless budget&.positive?

      { id: id, percent: (values.fetch(456, BigDecimal('0')) / budget * 100).round(1), budget: budget, observed: values.fetch(456, BigDecimal('0')) }
    end
    @chart_top = ranked.sort_by { |row| -row[:percent] }.first(TOP_POSITIONS)
  end

  def chart_decimal(value)
    text = value.to_s.strip
    text.match?(/\A-?\d+(\.\d+)?\z/) ? BigDecimal(text) : nil
  end
  private :load_multi_filters, :load_project_filters, :build_charts, :chart_decimal, :load_position_labels, :option_label
end
