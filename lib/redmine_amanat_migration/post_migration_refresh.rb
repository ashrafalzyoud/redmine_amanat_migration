# frozen_string_literal: true

require 'json'

module RedmineAmanatMigration
  # Financial callbacks are bypassed by the migration's SQL based tree edits.
  # Re-run the unified tender refresh only after the transaction has committed;
  # refresh failures are logged and reported without undoing a completed move.
  module PostMigrationRefresh
    module_function

    def call(issue_ids:, operation:, financial_position_ids: [], financial_reserve_ids: {}, record_followup: true)
      ids = Array(issue_ids).filter_map { |id| Integer(id, exception: false) }.select(&:positive?).uniq
      results = ids.map do |id|
        issue = Issue.find_by(id: id)
        next({ issue_id: id, status: :missing, message: 'السجل غير موجود بعد اكتمال العملية' }) unless issue

        status = RedmineMyRules::Services::TenderFinancialRefresh.call(issue)
        details = issue.instance_variable_get(RedmineMyRules::Services::TenderFinancialRefresh::RESULT_IVAR)
        { issue_id: id, status: status, message: details&.dig(:message) }
      rescue StandardError => e
        Rails.logger.error("[redmine_amanat_migration][post_refresh] operation=#{operation} issue_id=#{id} class=#{e.class} message=#{e.message.inspect}")
        { issue_id: id, status: :error, message: "#{e.class}: #{e.message}" }
      end
      position_ids = Array(financial_position_ids).filter_map { |id| Integer(id, exception: false) }.select(&:positive?).uniq
      reserve_ids = (financial_reserve_ids || {}).each_with_object({}) do |(position_id, reserve_id), result|
        position_key = Integer(position_id.to_s, 10, exception: false)
        reserve_key = Integer(reserve_id.to_s, 10, exception: false)
        result[position_key] = reserve_key if position_key&.positive? && reserve_key&.positive?
      end
      position_results = position_ids.map do |id|
        position = Issue.find_by(id: id)
        next({ issue_id: id, status: :missing, message: 'الموقف المالي السابق غير موجود بعد اكتمال العملية' }) unless position

        position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
        unless position.tracker_id.to_i == position_tracker_id
          next({ issue_id: id, status: :skipped, message: 'السجل ليس موقفاً مالياً للإدارة' })
        end

        calculator = RedmineMyRules::Services::FinancialPositionCalculator
        calculator.call(position, 'حساب الموقف المالي جديد 1', persist: true)
        position.update_column(:updated_on, Time.current) if position.respond_to?(:update_column)

        reserve_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_annual_reserve)
        reserve = if reserve_ids[id]
                    Issue.find_by(id: reserve_ids.fetch(id), tracker_id: reserve_tracker_id)
                  else
                    parent = position.parent
                    parent if parent && parent.tracker_id.to_i == reserve_tracker_id
                  end
        if reserve_ids[id] && !reserve
          next({ issue_id: id, status: :reserve_missing, message: "المخصص السنوي ##{reserve_ids[id]} غير موجود بعد اكتمال الترحيل" })
        end
        if reserve
          if position.parent_id.to_i != reserve.id.to_i
            RedmineMyRules.with_workflows_suppressed do
              position.parent_issue_id = reserve.id
              position.save!
            end
            position.reload
          end
          calculator.call(reserve, 'حساب المخصص السنوي الاجمالي', persist: true)
          reserve.update_column(:updated_on, Time.current) if reserve.respond_to?(:update_column)
        end
        { issue_id: id, status: :success, annual_reserve_id: reserve&.id }
      rescue StandardError => e
        Rails.logger.error("[redmine_amanat_migration][post_refresh] operation=#{operation} financial_position_id=#{id} class=#{e.class} message=#{e.message.inspect}")
        { issue_id: id, status: :error, message: "#{e.class}: #{e.message}" }
      end
      all_results = results + position_results
      expected_noop_statuses = %i[not_applicable tracker_not_configured no_project]
      # Migration refreshes the selected 184/212 pair directly, so a disabled
      # project-level annual workflow must not force users to edit the new item
      # just to trigger that same calculation again.
      expected_noop_statuses << :rule_disabled unless position_ids.empty?
      successful = all_results.all? { |row| row[:status] == :success || expected_noop_statuses.include?(row[:status]) }
      summary = { status: successful ? :success : :partial, operation: operation, results: all_results }
      Rails.logger.info("[redmine_amanat_migration][post_refresh] operation=#{operation} status=#{summary[:status]} results=#{all_results.map { |row| [row[:issue_id], row[:status]] }.inspect}")
      if record_followup && !successful
        # A completed move must stay :partial even if the follow-up row cannot
        # be stored (for example the table is not migrated yet).
        begin
          AmanatFinancialFollowup.create!(operation: operation, state: 'pending',
            payload: JSON.generate(issue_ids: ids, financial_position_ids: position_ids, financial_reserve_ids: reserve_ids),
            result: JSON.generate(summary))
        rescue StandardError => e
          Rails.logger.error("[redmine_amanat_migration][post_refresh] followup_failed operation=#{operation} class=#{e.class} message=#{e.message.inspect}")
          summary[:followup_error] = "#{e.class}: #{e.message}"
        end
      end
      summary
    rescue StandardError => e
      Rails.logger.error("[redmine_amanat_migration][post_refresh] operation=#{operation} class=#{e.class} message=#{e.message.inspect}")
      { status: :error, operation: operation, results: [], message: "#{e.class}: #{e.message}" }
    end
  end
end
