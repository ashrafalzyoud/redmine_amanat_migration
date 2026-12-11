# frozen_string_literal: true
class AmanatPerformanceController < ApplicationController
  before_action :require_admin
  def index
    @rows = RedmineMyRules::Services::PerformanceMonitor.snapshot.sort_by { |_name, row| -row[:total_ms] }
  end
end
