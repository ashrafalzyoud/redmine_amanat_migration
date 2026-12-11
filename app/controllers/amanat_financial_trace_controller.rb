# frozen_string_literal: true
class AmanatFinancialTraceController < ApplicationController
  before_action :require_admin
  def index
    @issue = Issue.visible(User.current).find_by(id: params[:issue_id]) if params[:issue_id].present?
    return unless @issue
    @chain = []
    current = @issue
    while current && @chain.size < 20 && !@chain.any? { |item| item.id == current.id }
      @chain << current
      current = current.parent
    end
    source = @chain.find { |item| (RedmineMyRules::Configuration.tender_tracker_ids(:settlement) + RedmineMyRules::Configuration.tender_tracker_ids(:trust)).include?(item.tracker_id.to_i) }
    position = RedmineMyRules::Services::TenderFinancialRefresh.financial_position_for(source)
    @chain += [position, position&.parent].compact
    @chain.uniq!(&:id)
    @roles = [:observed, :referral, :paid, :unpaid, :submitted, :savings]
  end
end
