# frozen_string_literal: true
require 'json'
class AmanatFollowupsController < ApplicationController
  before_action :require_admin
  protect_from_forgery with: :exception
  def index
    @rows = AmanatFinancialFollowup.order(id: :desc).limit(100)
  end
  def retry_refresh
    row = AmanatFinancialFollowup.find(params[:id])
    row.with_lock do
      unless row.state == 'resolved'
        data = JSON.parse(row.payload)
        result = RedmineAmanatMigration::PostMigrationRefresh.call(
          issue_ids: data.fetch('issue_ids'), operation: row.operation,
          financial_position_ids: data.fetch('financial_position_ids'),
          financial_reserve_ids: data.fetch('financial_reserve_ids'), record_followup: false)
        row.update!(state: result[:status] == :success ? 'resolved' : 'pending', result: JSON.generate(result))
      end
    end
    redirect_to amanat_followups_path
  end
end
