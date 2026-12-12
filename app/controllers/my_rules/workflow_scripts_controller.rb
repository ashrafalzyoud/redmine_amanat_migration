# frozen_string_literal: true

require 'digest'

module MyRules
  class WorkflowScriptsController < ApplicationController
    before_action :require_admin
    before_action :find_script

    def show
      @editing = params[:edit] == '1'
    end

    def update
      @editing = true
      unless @record
        render :show, status: :service_unavailable
        return
      end

      previous_source = @source
      @source = params[:source].to_s
      unless params[:revision] == revision(previous_source)
        @error = 'تغير السكربت منذ فتح الصفحة. افتح النسخة الحالية وقارنها بمسودتك قبل إعادة الحفظ.'
        render :show, status: :conflict
        return
      end

      @record.source = @source
      if @record.save
        Rails.logger.info("[redmine_my_rules] script_updated path=#{@path.inspect} user_id=#{User.current.id}")
        flash[:notice] = 'تم حفظ السكربت.'
        redirect_to amanat_workflow_script_path(script: @path)
      else
        @error = @record.errors.full_messages.join("\n")
        render :show, status: :unprocessable_entity
      end
    rescue ActiveRecord::StaleObjectError, ActiveRecord::RecordNotUnique
      @error = 'حُفظت نسخة أحدث من السكربت. افتح النسخة الحالية وقارنها بمسودتك.'
      render :show, status: :conflict
    end

    private

    def find_script
      @path = params[:script].to_s
      runner = RedmineMyRules::WorkflowRunner
      @workflow = runner::MANIFEST.find { |rule| rule.fetch('events').value?(@path) }
      return render_404 unless @workflow

      @record = AmanatWorkflowScript.find_or_initialize_by(script_path: @path) if AmanatWorkflowScript.table_exists?
      @source = @record&.source || runner::SCRIPT_SOURCES.fetch(File.join(runner::ROOT, @path))
      @revision = revision(@source)
    end

    def revision(source)
      Digest::SHA256.hexdigest([@record&.lock_version, source].join("\0"))
    end
  end
end
