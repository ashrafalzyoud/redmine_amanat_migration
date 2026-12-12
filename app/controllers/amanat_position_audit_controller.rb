# frozen_string_literal: true

require 'csv'

# Audit center: stored values of positions (184) and annual reserves (212)
# against a fresh calculation. `index` and `reconcile` only read; the update
# buttons of `reconcile` post to the per-project bulk refresh, which keeps its
# own guards (blocked positions are never updated).
class AmanatPositionAuditController < ApplicationController
  before_action :require_admin

  MAX_LIMIT = 2000
  DEFAULT_LIMIT = 200

  def index
    @projects = Project.where(id: RedmineMyRules::Services::PositionAudit.default_project_ids).order(:name)
    @limit = params[:limit].to_i.clamp(1, MAX_LIMIT) if params[:limit].present?
    @limit ||= DEFAULT_LIMIT
    @project_ids = Array(params[:project_ids]).map(&:to_i).reject(&:zero?)
    return unless params[:run].present?

    @report = RedmineMyRules::Services::PositionAudit.run(project_ids: @project_ids, limit: @limit)
    respond_to do |format|
      format.html
      format.csv { send_data csv_for(@report[:rows]), type: 'text/csv; charset=utf-8', filename: 'position_audit.csv' }
    end
  end

  MAX_RECONCILE_PROJECTS = 10
  MAX_RECONCILE_POSITIONS = 300

  # Positions that no longer match their items, across the chosen projects.
  # Read-only: reads every item of every scanned position, so it is capped.
  def reconcile
    @projects = Project.where(id: RedmineMyRules::Services::PositionAudit.default_project_ids).order(:name)
    @project_ids = Array(params[:project_ids]).map(&:to_i).reject(&:zero?)
    return unless params[:run].present?

    scan = @projects.select { |project| @project_ids.empty? || @project_ids.include?(project.id) }
    @cut_projects = scan.size > MAX_RECONCILE_PROJECTS
    @report = scan.first(MAX_RECONCILE_PROJECTS).map { |project| reconcile_project(project) }
  end

  private

  def reconcile_project(project)
    tracker = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
    positions = Issue.where(project_id: project.id, tracker_id: tracker).order(:id).limit(MAX_RECONCILE_POSITIONS + 1).to_a
    cut = positions.size > MAX_RECONCILE_POSITIONS
    entries = positions.first(MAX_RECONCILE_POSITIONS).filter_map do |position|
      result = RedmineAmanatMigration::PositionSummary.new(project: project, user: User.current, position: position).call
      status = RedmineAmanatMigration::PositionSummary.status_for(result)
      { position: position, result: result, status: status } if status.needs_update
    end
    { project: project, scanned: [positions.size, MAX_RECONCILE_POSITIONS].min, cut: cut, entries: entries }
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][reconcile] project_id=#{project.id} #{e.class}: #{e.message}")
    { project: project, scanned: 0, cut: false, entries: [], error: e.message }
  end

  def csv_for(rows)
    CSV.generate do |csv|
      csv << %w[kind issue_id project_id field_id stored expected]
      rows.each do |f|
        csv << [f[:kind], f[:issue_id], f[:project_id], f[:field_id], f[:stored].to_s('F'), f[:expected].to_s('F')]
      end
    end
  end
end
