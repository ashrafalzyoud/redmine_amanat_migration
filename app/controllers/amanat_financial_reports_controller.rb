# frozen_string_literal: true
require 'bigdecimal'

# Read-only project financial screens: health check, forecast, year-over-year
# comparison, planning what-if, year-end closing report and timeline.
# None of these actions writes data.
class AmanatFinancialReportsController < ApplicationController
  before_action :require_login
  before_action :find_project_and_authorize
  helper_method :position_label, :money
  Reports = RedmineAmanatMigration::FinancialReports

  def health
    @amanat_section = :health
    load_positions
    @findings = Reports.health(@positions)
    @checked = @positions.size
  end

  def forecast
    @amanat_section = :forecast
    load_positions
    month = RedmineMyRules::Configuration.setting('fiscal_year_start_month').to_i
    @forecast = Reports.forecast(@positions, today: Date.today, year_start_month: month.zero? ? 1 : month)
                       .sort_by { |line| [line[:status] == :ok ? 1 : 0, -(line[:consumed_pct] || 0)] }
  end

  def comparison
    @amanat_section = :comparison
    @groups = Reports.compare_years(dashboard.annual_reserves)
  rescue RedmineAmanatMigration::ConfigurationError => e
    @dashboard_error = e.message
    @groups = []
  end

  def planning
    @amanat_section = :planning
    load_positions
    @basis = params[:basis] == 'budget' ? :budget : :observed
    @growth = params[:growth].to_s.strip.match?(/\A-?\d{1,3}(\.\d{1,2})?\z/) ? params[:growth].to_s.strip : '0'
    @plan = Reports.plan(@positions, growth_percent: @growth, basis: @basis)
  end

  def closing
    @amanat_section = :closing
    load_positions
    @report = Reports.closing_report(@positions)
    respond_to do |format|
      format.html
      format.csv do
        send_data "﻿" + Reports.closing_csv(@report, label_for: ->(row) { position_label(row) }),
                  type: 'text/csv; charset=utf-8', filename: "closing-#{@project.identifier}-#{Date.today.iso8601}.csv"
      end
    end
  end

  # Value changes of the six financial fields (and allocation / remaining)
  # recorded in issue journals. Updates written without a journal do not show.
  def timeline
    @amanat_section = :timeline
    load_positions
    ids = @positions.map { |row| row[:issue].id }
    dash = RedmineAmanatMigration::ProjectDashboard
    field_ids = (dash::SUMMARY_FIELDS.values + [dash::OVERVIEW_FIELDS[:annual_budget], dash::OVERVIEW_FIELDS[:remaining_budget]]).compact.uniq
    @field_names = IssueCustomField.where(id: field_ids).pluck(:id, :name).to_h
    @details = if ids.empty?
                 []
               else
                 JournalDetail.joins(:journal)
                              .where(journals: { journalized_type: 'Issue', journalized_id: ids },
                                     property: 'cf', prop_key: field_ids.map(&:to_s))
                              .includes(journal: :user)
                              .order('journals.created_on DESC, journals.id DESC').limit(300).to_a
               end
    @label_by_issue = @positions.to_h { |row| [row[:issue].id, position_label(row)] }
  end

  private

  def dashboard
    RedmineAmanatMigration::ProjectDashboard.new(project: @project, user: User.current)
  end

  def load_positions
    @positions = dashboard.positions
  rescue RedmineAmanatMigration::ConfigurationError => e
    @dashboard_error = e.message
    @positions = []
  end

  def find_project_and_authorize
    @project = Project.find(params[:project_id])
    return render_404 unless @project.visible?
    return render_403 unless @project.module_enabled?('amanat_migration')

    render_403 unless User.current.allowed_to?(:view_amanat_migration_dashboard, @project)
  rescue ActiveRecord::RecordNotFound
    render_404
  end

  def position_label(row)
    parts = [row[:general_number].presence, row[:sub_number].presence].compact.join(' / ')
    "##{row[:issue].id} #{row[:tracker]&.name || "Tracker #{row[:tracker_id]}"}#{" (#{parts})" unless parts.empty?}"
  end

  def money(value)
    helpers.number_with_delimiter(Reports.dec(value).round(3).to_s('F'))
  end
end
