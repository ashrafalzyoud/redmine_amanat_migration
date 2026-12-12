# frozen_string_literal: true

require 'csv'

# Read-only audit center: stored values of positions (184) and annual reserves
# (212) against a fresh calculation. Nothing is ever written here.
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

  private

  def csv_for(rows)
    CSV.generate do |csv|
      csv << %w[kind issue_id project_id field_id stored expected]
      rows.each do |f|
        csv << [f[:kind], f[:issue_id], f[:project_id], f[:field_id], f[:stored].to_s('F'), f[:expected].to_s('F')]
      end
    end
  end
end
