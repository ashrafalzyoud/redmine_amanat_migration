# frozen_string_literal: true

require 'yaml'
require 'bigdecimal'
require_relative 'decimal_value'

module RedmineAmanatMigration
  # Read model for the project-level Amanat workspace. It uses the same
  # position keys and allowed tracker IDs as My Rules / FinancialPositionCalculator.
  class ProjectDashboard
    # Every site-specific ID comes from config/ids.yml (the same registry the
    # rules engine uses). Nothing numeric is hard-coded in this file.
    IDS_FILE = File.expand_path('../../config/ids.yml', __dir__)
    REGISTRY = YAML.load_file(IDS_FILE).freeze
    private_constant :REGISTRY

    def self.registry_hash(name)
      REGISTRY.fetch(name).to_h { |key, value| [key.to_sym, Integer(value)] }.freeze
    end
    SUMMARY_FIELDS = registry_hash('dashboard_summary_fields')
    OVERVIEW_FIELDS = registry_hash('dashboard_overview_fields')
    ANNUAL_RESERVE_TRACKER_ID = REGISTRY.fetch('trackers').fetch('tender_annual_reserve')
    ANNUAL_RESERVE_FIELDS = registry_hash('annual_reserve_fields')
    GENERAL_NUMBER_FIELD_ID = REGISTRY.fetch('fields').fetch('general_number')
    SUB_NUMBER_FIELD_ID = REGISTRY.fetch('fields').fetch('sub_number')
    TYPE_FIELD_ID = REGISTRY.fetch('fields').fetch('amanat_type')
    BUDGET_KEY_FIELD_ID = REGISTRY.fetch('fields').fetch('amanat_budget_key')
    BUDGET_WORK_ITEM_CLASS_FIELD_ID = REGISTRY.fetch('fields').fetch('budget_work_item_class')
    BUDGET_WORK_ITEM_CLASS_VALUE = REGISTRY.fetch('values').fetch('budget_work_item_class').to_s
    ITEM_MIGRATED_STATUS_ID = REGISTRY.fetch('statuses').fetch('item_migrated').to_i
    ITEM_FULLY_PAID_STATUS_ID = REGISTRY.fetch('statuses').fetch('item_fully_paid').to_i
    ITEM_CANCELED_STATUS_ID = REGISTRY.fetch('statuses').fetch('item_canceled').to_i
    COMPANY_FULLY_PAID_STATUS_ID = REGISTRY.fetch('statuses').fetch('company_fully_paid').to_i
    COMPANY_TERMINATED_STATUS_ID = REGISTRY.fetch('statuses').fetch('company_terminated').to_i
    PAYMENT_PAID_STATUS_ID = REGISTRY.fetch('statuses').fetch('paid').to_i
    PAYMENT_CANCELED_STATUS_ID = REGISTRY.fetch('statuses').fetch('payment_canceled').to_i
    COMPANY_MIGRATED_STATUS_ID = ITEM_MIGRATED_STATUS_ID
    PAYMENT_MIGRATED_STATUS_ID = ITEM_MIGRATED_STATUS_ID
    COMPANY_EXCLUDED_STATUS_IDS = (%w[company_fully_paid company_terminated].map { |key| REGISTRY.fetch('statuses').fetch(key).to_i } + [COMPANY_MIGRATED_STATUS_ID]).freeze
    PAYMENT_CLOSED_STATUS_IDS = (%w[paid payment_canceled].map { |key| REGISTRY.fetch('statuses').fetch(key).to_i } + [PAYMENT_MIGRATED_STATUS_ID]).freeze
    COMPANY_TRACKER_ID = REGISTRY.fetch('trackers').fetch('tender_work_item')
    PAYMENT_TRACKER_ID = REGISTRY.fetch('trackers').fetch('tender_payment')
    MIGRATION_TABLE = 'amanat_migration_runs'

    MAX_SUBPROJECTS = 50
    PERMISSION = :view_amanat_migration_dashboard

    # Display only: the positions of the project and of its sub-projects the user
    # may view. Each row carries :project. Migration screens keep a single project.
    def self.positions_with_subprojects(project:, user:, overview: false, dashboard_class: self)
      rows_with_subprojects(project: project, user: user, dashboard_class: dashboard_class) do |dashboard|
        overview ? dashboard.overview_positions : dashboard.positions
      end
    end

    def self.annual_reserves_with_subprojects(project:, user:, dashboard_class: self)
      rows_with_subprojects(project: project, user: user, dashboard_class: dashboard_class, &:annual_reserves)
    end

    def self.rows_with_subprojects(project:, user:, dashboard_class:)
      projects = [project] + display_subprojects(project, user)
      projects.each_with_index.flat_map do |current, index|
        begin
          rows = yield(dashboard_class.new(project: current, user: user))
        rescue RedmineAmanatMigration::ConfigurationError
          raise if index.zero?

          rows = []
        end
        rows.map { |row| row.merge(project: current) }
      end
    end
    private_class_method :rows_with_subprojects

    def self.display_subprojects(project, user)
      project.descendants.to_a.select { |child| user.allowed_to?(PERMISSION, child) }.first(MAX_SUBPROJECTS)
    end

    # The project column is shown only when the rows come from more than one project.
    def self.multiple_projects?(rows)
      rows.map { |row| row[:project]&.id }.compact.uniq.size > 1
    end

    attr_reader :project, :user

    def initialize(project:, user:)
      @project = project
      @user = user
    end

    def positions(budget_only: false)
      scope = Issue.visible(user).where(project_id: project.id, tracker_id: position_tracker_id).includes(:status)
      rows = scope.order(:id).to_a
      return [] if rows.empty?

      number_field_ids = number_fields
      number_fields_by_id = IssueCustomField.where(id: number_field_ids).index_by(&:id)
      fields = SUMMARY_FIELDS.values + OVERVIEW_FIELDS.values + number_field_ids + [TYPE_FIELD_ID, BUDGET_KEY_FIELD_ID]
      values = custom_values_by_issue(rows.map(&:id), fields)
      type_ids = rows.map { |position| values.fetch(position.id, {})[TYPE_FIELD_ID].to_s.to_i }.reject(&:zero?).uniq
      trust_tracker_ids = RedmineMyRules::Configuration.tender_tracker_ids(:trust)
      trust_types = type_ids & trust_tracker_ids
      ordinary_types = type_ids - trust_tracker_ids
      ordinary_rows = if ordinary_types.empty?
                        []
                      else
                        Issue.visible(user).where(project_id: project.id, tracker_id: ordinary_types)
                             .pluck(:id, :tracker_id, :status_id)
                             .map { |id, tracker_id, status_id| [id, tracker_id, status_id, nil] }
                      end
      trust_rows = if trust_types.empty?
                     []
                   else
                     Issue.visible(user).where(project_id: project.id, tracker_id: trust_types)
                          .joins(:custom_values)
                          .where(custom_values: { custom_field_id: BUDGET_KEY_FIELD_ID })
                          .distinct.pluck('issues.id', 'issues.tracker_id', 'issues.status_id', 'custom_values.value')
                   end
      candidate_rows = ordinary_rows + trust_rows
      candidate_ids = candidate_rows.map { |row| row[0].to_i }.uniq
      target_runs = migration_run_details_by_target(candidate_ids)
      target_source_ids = target_runs.transform_values { |run| run['source_issue_id'].to_i }
      source_issues = target_source_ids.values.uniq.then do |ids|
        ids.empty? ? {} : Issue.visible(user).where(id: ids).includes(:status).index_by(&:id)
      end
      source_id_by_item = candidate_ids.to_h { |id| [id, target_source_ids[id] || id] }
      if budget_only && candidate_rows.any?
        budget_item_ids = CustomValue.where(customized_type: 'Issue', customized_id: candidate_ids,
          custom_field_id: BUDGET_WORK_ITEM_CLASS_FIELD_ID, value: BUDGET_WORK_ITEM_CLASS_VALUE)
                                     .pluck(:customized_id).map(&:to_i).to_set
        candidate_rows.select! do |id, tracker_id, _status_id, _key|
          # A trust/Amanat tracker can be the destination of a budget item,
          # but must never become a separate source group on this screen.
          # Keep only positions whose own linked work items are marked 719=1434.
          !trust_tracker_ids.include?(tracker_id.to_i) && budget_item_ids.include?(id.to_i)
        end
        candidate_rows.map! do |id, tracker_id, status_id, key|
          source = source_issues[source_id_by_item[id.to_i]]
          [id, tracker_id, source&.status_id || status_id, key]
        end
      end
      items_by_position_key = candidate_rows.group_by do |_id, tracker_id, _status_id, key|
        trust_tracker_ids.include?(tracker_id.to_i) ? [tracker_id.to_i, key.to_s.strip] : [tracker_id.to_i, nil]
      end
      candidate_ids = candidate_rows.map { |row| row[0].to_i }.uniq
      candidate_source_ids = candidate_ids.map { |id| source_id_by_item[id] || id }.uniq
      runs_by_source = migration_runs(candidate_source_ids)
      migration_runs_by_item = candidate_ids.each_with_object({}) do |candidate_id, index|
        source_id = source_id_by_item[candidate_id] || candidate_id
        run = target_runs[candidate_id] || runs_by_source[source_id]
        index[candidate_id] = run if run
      end
      migrated_ids = migration_runs_by_item.keys.to_set
      candidate_by_source_id = candidate_ids.to_h { |candidate_id| [source_id_by_item[candidate_id] || candidate_id, candidate_id] }
      source_company_rows = candidate_source_ids.empty? ? [] : Issue.visible(user).where(project_id: project.id,
        parent_id: candidate_source_ids, tracker_id: COMPANY_TRACKER_ID).pluck(:id, :parent_id, :status_id)
      source_company_rows.map! do |company_id, source_id, status_id|
        [company_id, candidate_by_source_id[source_id.to_i], status_id]
      end
      source_company_to_item = source_company_rows.to_h { |company_id, item_id, _status_id| [company_id.to_i, item_id.to_i] }
      source_company_status_by_id = source_company_rows.to_h { |company_id, _item_id, status_id| [company_id.to_i, status_id.to_i] }
      source_company_state_counts = Hash.new { |hash, key| hash[key] = { total: 0, canceled: 0, fully_paid: 0 } }
      source_company_rows.each do |_company_id, item_id, status_id|
        counts = source_company_state_counts[item_id.to_i]
        counts[:total] += 1
        counts[:canceled] += 1 if status_id.to_i == COMPANY_TERMINATED_STATUS_ID
        counts[:fully_paid] += 1 if status_id.to_i == COMPANY_FULLY_PAID_STATUS_ID
      end
      source_company_counts = source_company_rows.each_with_object(Hash.new(0)) do |(_company_id, item_id, status_id), counts|
        counts[item_id.to_i] += 1 unless COMPANY_EXCLUDED_STATUS_IDS.include?(status_id.to_i)
      end
      source_open_company_counts = source_company_rows.each_with_object(Hash.new(0)) do |(_company_id, item_id, status_id), counts|
        counts[item_id.to_i] += 1 unless COMPANY_EXCLUDED_STATUS_IDS.include?(status_id.to_i)
      end
      source_payments_by_item = Hash.new(0)
      source_open_payments_by_item = Hash.new(0)
      source_payment_state_counts = Hash.new { |hash, key| hash[key] = { total: 0, canceled: 0, fully_paid: 0 } }
      unless source_company_to_item.empty?
        Issue.visible(user).where(project_id: project.id, parent_id: source_company_to_item.keys,
                                  tracker_id: PAYMENT_TRACKER_ID).pluck(:parent_id, :status_id).each do |company_id, status_id|
          item_id = source_company_to_item[company_id.to_i]
          source_payments_by_item[item_id] += 1
          payment_counts = source_payment_state_counts[item_id]
          payment_counts[:total] += 1
          payment_counts[:canceled] += 1 if status_id.to_i == PAYMENT_CANCELED_STATUS_ID
          payment_counts[:fully_paid] += 1 if status_id.to_i == PAYMENT_PAID_STATUS_ID
          company_status_id = source_company_status_by_id[company_id.to_i].to_i
          if !PAYMENT_CLOSED_STATUS_IDS.include?(status_id.to_i) && !COMPANY_EXCLUDED_STATUS_IDS.include?(company_status_id)
            source_open_payments_by_item[item_id] += 1
          end
        end
      end
      target_item_to_source = migration_runs_by_item.each_with_object({}) do |(candidate_item_id, run), index|
        index[run['new_issue_id'].to_i] = candidate_item_id.to_i
      end
      target_company_rows = if target_item_to_source.empty?
                              []
                            else
                              Issue.visible(user).where(project_id: project.id, parent_id: target_item_to_source.keys,
                                                        tracker_id: COMPANY_TRACKER_ID).pluck(:id, :parent_id, :status_id)
                            end
      target_company_rows.select! { |_company_id, _target_item_id, status_id| !COMPANY_EXCLUDED_STATUS_IDS.include?(status_id.to_i) }
      migrated_companies_by_item = target_company_rows.each_with_object(Hash.new(0)) do |(_company_id, target_item_id, _status_id), counts|
        source_item_id = target_item_to_source[target_item_id.to_i]
        counts[source_item_id] += 1 if source_item_id
      end
      migrated_company_to_item = target_company_rows.to_h do |company_id, target_item_id, _status_id|
        [company_id.to_i, target_item_to_source[target_item_id.to_i]]
      end
      migrated_payments_by_item = Hash.new(0)
      unless migrated_company_to_item.empty?
        Issue.visible(user).where(project_id: project.id, parent_id: migrated_company_to_item.keys,
                                  tracker_id: PAYMENT_TRACKER_ID).where.not(status_id: PAYMENT_CLOSED_STATUS_IDS)
                                     .pluck(:parent_id).each do |company_id|
          migrated_payments_by_item[migrated_company_to_item[company_id.to_i]] += 1
        end
      end
      unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
      unpaid_source_values = custom_values_by_issue(candidate_source_ids, [unpaid_field])
      unpaid_values = candidate_ids.to_h do |candidate_id|
        source_id = source_id_by_item[candidate_id] || candidate_id
        [candidate_id, unpaid_source_values.fetch(source_id, {})]
      end
      status_ids = candidate_rows.map { |row| row[2].to_i }.uniq
      statuses = IssueStatus.where(id: status_ids).index_by(&:id)
      trackers = Tracker.where(id: type_ids).index_by(&:id)

      rows.map do |position|
        value_map = values.fetch(position.id, {})
        type_id = value_map[TYPE_FIELD_ID].to_s.to_i
        budget_key = value_map[BUDGET_KEY_FIELD_ID].to_s.strip
        item_key = trust_tracker_ids.include?(type_id) ? [type_id, budget_key] : [type_id, nil]
        items = items_by_position_key.fetch(item_key, [])
        overview_values = OVERVIEW_FIELDS.transform_values do |field_id|
          if [OVERVIEW_FIELDS[:annual_budget], OVERVIEW_FIELDS[:remaining_budget]].include?(field_id)
            decimal_amount(value_map[field_id])
          else
            value_map[field_id].to_s.to_i
          end
        end
        # 707 means the request count after canceled requests are excluded.
        # Calculate it from the source values so a stale derived field is not shown.
        overview_values[:net_purchase_count] = overview_values[:purchase_count] - overview_values[:canceled_count]
        item_states = items.map do |item_id, _tracker_id, status_id, _key|
          status = statuses[status_id.to_i]
          if status_id.to_i == ITEM_FULLY_PAID_STATUS_ID || fully_paid?(unpaid_values.fetch(item_id.to_i, {})[unpaid_field], status)
            :fully_paid
          elsif status_id.to_i == ITEM_CANCELED_STATUS_ID
            :canceled
          elsif migrated_ids.include?(item_id) || status_id.to_i == ITEM_MIGRATED_STATUS_ID
            :migrated
          else
            :remaining
          end
        end
        counts = item_states.tally
        work_item_ids = items.map { |item_id, _item_tracker_id, _status_id, _key| item_id.to_i }
        remaining_work_item_ids = items.zip(item_states).filter_map do |(item_id, _item_tracker_id, _status_id, _key), state|
          item_id.to_i if state == :remaining
        end
        companies_count = work_item_ids.sum { |item_id| source_company_counts[item_id] }
        migrated_companies_count = work_item_ids.sum { |item_id| migrated_companies_by_item[item_id] }
        migrated_companies_count = [migrated_companies_count, companies_count].min
        companies_remaining_count = remaining_work_item_ids.sum { |item_id| source_open_company_counts[item_id] }
        payments_remaining_count = remaining_work_item_ids.sum { |item_id| source_open_payments_by_item[item_id] }
        payments_migrated_count = work_item_ids.sum { |item_id| migrated_payments_by_item[item_id] }
        companies_total_count = work_item_ids.sum { |item_id| source_company_state_counts[item_id][:total] }
        companies_canceled_count = work_item_ids.sum { |item_id| source_company_state_counts[item_id][:canceled] }
        companies_fully_paid_count = work_item_ids.sum { |item_id| source_company_state_counts[item_id][:fully_paid] }
        payments_total_count = work_item_ids.sum { |item_id| source_payment_state_counts[item_id][:total] }
        payments_canceled_count = work_item_ids.sum { |item_id| source_payment_state_counts[item_id][:canceled] }
        payments_fully_paid_count = work_item_ids.sum { |item_id| source_payment_state_counts[item_id][:fully_paid] }

        {
          issue: position,
          tracker_id: type_id,
          tracker: trackers[type_id],
          budget_key: budget_key,
          general_number: display_number(number_fields_by_id[number_field_ids[0]], value_map[number_field_ids[0]]),
          sub_number: display_number(number_fields_by_id[number_field_ids[1]], value_map[number_field_ids[1]]),
          totals: SUMMARY_FIELDS.transform_values { |field_id| decimal_amount(value_map[field_id]) },
          overview_values: overview_values,
          item_count: items.length,
          canceled_item_count: counts.fetch(:canceled, 0),
          migrated_count: counts.fetch(:migrated, 0),
          fully_paid_count: counts.fetch(:fully_paid, 0),
          eligible_item_count: counts.fetch(:migrated, 0) + counts.fetch(:remaining, 0),
          remaining_count: counts.fetch(:remaining, 0),
          companies_count: companies_count,
          companies_total_count: companies_total_count,
          companies_canceled_count: companies_canceled_count,
          companies_fully_paid_count: companies_fully_paid_count,
          companies_eligible_count: migrated_companies_count + companies_remaining_count,
          migrated_companies_count: migrated_companies_count,
          remaining_companies_count: companies_remaining_count,
          payments_count: payments_remaining_count + payments_migrated_count,
          payments_total_count: payments_total_count,
          payments_canceled_count: payments_canceled_count,
          payments_fully_paid_count: payments_fully_paid_count,
          payments_eligible_count: payments_remaining_count + payments_migrated_count,
          migrated_payments_count: payments_migrated_count,
          remaining_payments_count: payments_remaining_count,
          position_key: [type_id, budget_key]
        }
      end.sort_by do |row|
        [number_sort_key(row[:general_number]), number_sort_key(row[:sub_number]),
         row[:tracker_id].to_i, row[:issue].id.to_i]
      end
    end

    # Migration entry screen is limited to budget positions: at least one
    # child work item must be marked as budget by the same field/value used by
    # the budget-link screen (field 719 = 1434 from config/ids.yml).
    def migration_positions
      position_rows = positions(budget_only: true)
      return [] if position_rows.empty?

      eligible_position_ids = budget_link_groups.select { |group| group[:counts][:remaining].positive? }
                                                .map { |group| group[:source_position].id }.to_set
      position_rows.select { |row| eligible_position_ids.include?(row[:issue].id) }
    end

    def overview_positions
      positions.sort_by do |row|
        [number_sort_key(row[:general_number]), number_sort_key(row[:sub_number]),
         row[:tracker_id].to_i, row[:issue].id.to_i]
      end
    end

    # Start with project-local Tracker 184 positions, then read all requested
    # fields directly from each visible Tracker 212 parent (which may live in
    # another project).
    def annual_reserves
      positions = Issue.visible(user).where(project_id: project.id, tracker_id: position_tracker_id)
                        .includes(:tracker).order(:id).to_a
      parent_ids = positions.map(&:parent_id).compact.uniq
      parents = Issue.visible(user).where(tracker_id: ANNUAL_RESERVE_TRACKER_ID, id: parent_ids)
                      .includes(:tracker).index_by(&:id)
      reserve_positions = positions.filter_map do |position|
        parent = parents[position.parent_id]
        [position, parent] if parent
      end
      child_ids = reserve_positions.map { |position, _parent| position.id }
      annual_parent_ids = reserve_positions.map { |_position, parent| parent.id }
      all_field_ids = ANNUAL_RESERVE_FIELDS.values + [GENERAL_NUMBER_FIELD_ID, SUB_NUMBER_FIELD_ID, TYPE_FIELD_ID]
      values_by_issue = custom_values_by_issue(child_ids + annual_parent_ids, all_field_ids)
      number_fields = IssueCustomField.where(id: [GENERAL_NUMBER_FIELD_ID, SUB_NUMBER_FIELD_ID]).index_by(&:id)
      reserve_fields = IssueCustomField.where(id: ANNUAL_RESERVE_FIELDS.values).index_by(&:id)
      type_tracker_ids = reserve_positions.map do |position, _parent|
        values_by_issue.fetch(position.id, {})[TYPE_FIELD_ID].to_s.to_i
      end.reject(&:zero?).uniq
      type_trackers = Tracker.where(id: type_tracker_ids).index_by(&:id)

      reserve_positions.map do |position, parent|
        values = values_by_issue.fetch(parent.id, {})
        position_values = values_by_issue.fetch(position.id, {})
        type_id = position_values[TYPE_FIELD_ID].to_s.to_i
        {
          issue: position,
          parent: parent,
          tracker: type_trackers[type_id],
          budget_type: "#{display_number(number_fields[GENERAL_NUMBER_FIELD_ID], position_values[GENERAL_NUMBER_FIELD_ID]).presence || '—'} / #{display_number(number_fields[SUB_NUMBER_FIELD_ID], position_values[SUB_NUMBER_FIELD_ID]).presence || '—'}",
          fields: ANNUAL_RESERVE_FIELDS.transform_values do |field_id|
            field = reserve_fields[field_id]
            value = values[field_id]
            if %w[enumeration list].include?(field&.field_format)
              display_number(field, value)
            elsif %w[float].include?(field&.field_format)
              decimal_amount(value)
            elsif %w[int].include?(field&.field_format)
              value.to_s.to_i
            else
              value.to_s
            end
          end
        }
      end.sort_by { |row| [number_sort_key(row[:budget_type]), row[:tracker]&.id.to_i, row[:issue].id] }
    end

    # One source work item remains one row, even where several items map to
    # the same Amanat budget line. Field 719 belongs to work items (not 184
    # positions), so its budget classification is applied after child lookup.
    # Canceled and fully-paid counts remain visible and only leave eligibility.
    def budget_link_groups
      position_rows = positions(budget_only: true)
      return [] if position_rows.empty?

      position_rows.each_with_object([]) do |position_row, groups|
        position = position_row[:issue]
        config = position_configuration(position)
        trust_tracker_ids = RedmineMyRules::Configuration.tender_tracker_ids(:trust)
        # Amanat positions are destinations, never original budget groups.
        # Their linked migrated items may point back to 719=1434 sources, but
        # that must not promote the Amanat position into this screen's list.
        next if trust_tracker_ids.include?(config[:tracker_id].to_i)

        matched_items = matching_work_items(position, config[:tracker_id], config[:budget_key])
        next if matched_items.empty?

        items = budget_work_items(matched_items)
        runs = migration_run_details(items.map(&:id))
        next if items.empty?

        unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
        states = items.to_h do |item|
          run = runs[item.id]
          canceled = item.status_id.to_i == ITEM_CANCELED_STATUS_ID
          paid = item.status_id.to_i == ITEM_FULLY_PAID_STATUS_ID ||
                 (!canceled && fully_paid?(item.custom_field_value(unpaid_field), item.status))
          item_migrated = item.status_id.to_i == ITEM_MIGRATED_STATUS_ID
          [item.id, { run: run, canceled: canceled, fully_paid: paid,
                      status_migrated: item_migrated, eligible: !canceled && !paid }]
        end
        target_position_ids = runs.values.filter_map do |run|
          report = parse_run_report(run['report_json'])
          report.dig('new_amanat_item', 'budget_line', 'id').to_i
        end.uniq
        target_positions = Issue.visible(user).where(project_id: project.id, tracker_id: position_tracker_id,
                                                      id: target_position_ids).index_by(&:id)
        target_items = Issue.visible(user).where(project_id: project.id,
          id: runs.values.map { |run| run['new_issue_id'].to_i }).includes(:tracker).index_by(&:id)
        comparison_fields = {
          observed: RedmineMyRules::Configuration.tender_field_id(:observed),
          referral: RedmineMyRules::Configuration.tender_field_id(:referral),
          paid: RedmineMyRules::Configuration.tender_field_id(:paid),
          unpaid: RedmineMyRules::Configuration.tender_field_id(:unpaid),
          savings: RedmineMyRules::Configuration.tender_field_id(:savings)
        }
        decision_fields = decision_field_definitions
        detail_field_ids = (comparison_fields.values + decision_fields.values.compact.map(&:id)).uniq
        detail_values = custom_values_by_issue(items.map(&:id) + target_items.keys, detail_field_ids)
        financial_snapshots = migration_financial_snapshots(items.map(&:id))
        target_position_values = custom_values_by_issue(target_positions.keys, SUMMARY_FIELDS.values + OVERVIEW_FIELDS.values)
        target_stats = target_positions.transform_values do |target|
          values = target_position_values.fetch(target.id, {})
          {
            totals: SUMMARY_FIELDS.transform_values { |field_id| decimal_amount(values[field_id]) },
            annual_budget: decimal_amount(values[OVERVIEW_FIELDS[:annual_budget]]),
            remaining_budget: decimal_amount(values[OVERVIEW_FIELDS[:remaining_budget]])
          }
        end
        details = items.map do |item|
          state = states.fetch(item.id)
          run = state[:run]
          report = run && parse_run_report(run['report_json'])
          line = report&.dig('new_amanat_item', 'budget_line') || {}
          target_id = run && run['new_issue_id'].to_i
          target_position_id = line['id'].to_i
          source_values = detail_values.fetch(item.id, {})
          target_values = target_id ? detail_values.fetch(target_id, {}) : {}
          financial_snapshot = financial_snapshots[item.id.to_i]
          legacy_snapshot_values = financial_snapshot ? nil : pre_migration_custom_values(run, item.id)
          financial_differences = if target_id
                                    comparison_fields.to_h do |key, field_id|
                                      source_amount = if financial_snapshot
                                                        expected_id = financial_snapshot.dig('field_ids', key.to_s).to_i
                                                        expected_id == field_id.to_i ? financial_snapshot.dig('values', key.to_s) : nil
                                                      else
                                                        legacy_snapshot_values&.[](field_id)
                                                      end
                                      target_amount = target_values[field_id]
                                      if source_amount.blank? || target_amount.blank?
                                        [key, nil]
                                      else
                                        before_amount = decimal_amount(source_amount)
                                        after_amount = decimal_amount(target_amount)
                                        matches = (before_amount - after_amount).abs < BigDecimal('0.001')
                                        [key, { before: before_amount, after: after_amount, matches: matches }]
                                      end
                                    end
                                  else
                                    {}
                                  end
          decision_values = decision_fields.transform_values do |field|
            field && display_number(field, source_values[field.id])
          end
          financial_values = comparison_fields.transform_values { |field_id| source_values[field_id] }
          {
            source: item, target: target_items[target_id], target_tracker_name: line['tracker_name'].to_s,
            target_line: "#{line['general_label'].presence || '—'} / #{line['sub_label'].presence || '—'}",
            target_position: target_positions[target_position_id], migrated: !!run || state[:status_migrated],
            canceled: state[:canceled], fully_paid: state[:fully_paid], eligible: state[:eligible],
            financial_differences: financial_differences, financial_values: financial_values,
            decision_values: decision_values
          }
        end
        eligible = details.count { |item| item[:eligible] }
        migrated_eligible = details.count { |item| item[:eligible] && item[:migrated] }
        target_issue_ids = details.filter_map { |item| item[:target]&.id }.uniq
        target_company_rows = target_issue_ids.empty? ? [] : Issue.visible(user).where(project_id: project.id,
          parent_id: target_issue_ids, tracker_id: COMPANY_TRACKER_ID).pluck(:id, :parent_id, :status_id)
        target_company_rows.select! { |_company_id, _target_id, status_id| !COMPANY_EXCLUDED_STATUS_IDS.include?(status_id.to_i) }
        target_company_ids = target_company_rows.map(&:first)
        target_payment_rows = target_company_ids.empty? ? [] : Issue.visible(user).where(project_id: project.id,
          parent_id: target_company_ids, tracker_id: PAYMENT_TRACKER_ID).where.not(status_id: PAYMENT_CLOSED_STATUS_IDS).pluck(:id, :parent_id)
        target_counts = target_company_rows.each_with_object(Hash.new { |hash, key| hash[key] = { companies: 0, payments: 0 } }) do |(_company_id, target_id, _status_id), counts|
          counts[target_id.to_i][:companies] += 1
        end
        target_company_to_item = target_company_rows.to_h { |company_id, target_id, _status_id| [company_id.to_i, target_id.to_i] }
        target_payment_rows.each do |_payment_id, company_id|
          target_id = target_company_to_item[company_id.to_i]
          target_counts[target_id][:payments] += 1 if target_id
        end
        pairs = details.group_by { |item| item[:target_position]&.id }.map do |target_position_id, pair_items|
          pair_eligible = pair_items.count { |item| item[:eligible] }
          pair_migrated = pair_items.count { |item| item[:eligible] && item[:migrated] }
          pair_target_ids = pair_items.filter_map { |item| item[:target]&.id }
          target_financial = target_position_id && target_stats[target_position_id]
          target_financial = if target_financial
                               target_financial[:totals].merge(annual_budget: target_financial[:annual_budget],
                                 remaining_budget: target_financial[:remaining_budget])
                             end
          {
            target_position: target_position_id && target_positions[target_position_id],
            target_financial: target_financial,
            items: pair_items,
            counts: { total: pair_items.length, canceled: pair_items.count { |item| item[:canceled] },
              fully_paid: pair_items.count { |item| item[:fully_paid] }, eligible: pair_eligible,
              migrated: pair_migrated, remaining: pair_eligible - pair_migrated,
              companies: pair_target_ids.sum { |target_id| target_counts[target_id.to_i][:companies] },
              payments: pair_target_ids.sum { |target_id| target_counts[target_id.to_i][:payments] } }
          }
        end.sort_by { |pair| pair[:target_position] ? [0, pair[:target_position].id] : [1, 0] }
        groups << {
          source_position: position,
          source_type: position_row[:tracker]&.name || "Tracker ##{position_row[:tracker_id]}",
          source_line: "#{position_row[:general_number].presence || '—'} / #{position_row[:sub_number].presence || '—'}",
          source_financial: position_row[:totals].merge(annual_budget: position_row[:overview_values][:annual_budget],
            remaining_budget: position_row[:overview_values][:remaining_budget]),
          items: details,
          counts: { total: details.length, canceled: details.count { |item| item[:canceled] },
            fully_paid: details.count { |item| item[:fully_paid] }, eligible: eligible,
            migrated: migrated_eligible, remaining: eligible - migrated_eligible },
          pairs: pairs
        }
      end
    end

    def position_detail(position_id)
      position = Issue.visible(user).where(project_id: project.id, tracker_id: position_tracker_id)
                      .includes(:status).find_by(id: position_id)
      return nil unless position

      config = position_configuration(position)
      items = budget_work_items(matching_work_items(position, config[:tracker_id], config[:budget_key]))
      migrated = migration_runs(items.map(&:id))
      unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
      number_field_ids = number_fields
      number_fields_by_id = IssueCustomField.where(id: number_field_ids).index_by(&:id)
      financial_field_ids = (SUMMARY_FIELDS.values + number_field_ids + [418, unpaid_field]).uniq
      item_values = custom_values_by_issue(items.map(&:id), financial_field_ids)
      companies = items.empty? ? [] : Issue.visible(user).where(project_id: project.id, parent_id: items.map(&:id), tracker_id: COMPANY_TRACKER_ID)
                                  .order(:id).pluck(:id, :parent_id)
      company_ids = companies.map(&:first)
      payment_rows = company_ids.empty? ? [] : Issue.visible(user).where(project_id: project.id, parent_id: company_ids, tracker_id: PAYMENT_TRACKER_ID)
                                              .order(:id).pluck(:id, :parent_id)
      payment_ids = payment_rows.map(&:first)
      company_counts = companies.group_by { |_company_id, item_id| item_id.to_i }.transform_values(&:length)
      companies_by_item = companies.group_by { |_company_id, item_id| item_id.to_i }
      payments_by_company = payment_rows.group_by { |_payment_id, company_id| company_id.to_i }
      visible_companies = Issue.visible(user).where(id: company_ids).includes(:tracker, :status).index_by(&:id)
      visible_payments = Issue.visible(user).where(id: payment_ids).includes(:tracker, :status).index_by(&:id)
      payments_by_item = companies.each_with_object(Hash.new(0)) do |(company_id, item_id), counts|
        counts[item_id.to_i] += payments_by_company.fetch(company_id.to_i, []).length
      end
      migration_targets = migrated.values.map { |run| run['new_issue_id'].to_i }
      migrated_values = custom_values_by_issue(migration_targets, financial_field_ids + [418])
      migrated_issues = Issue.visible(user).where(id: migration_targets).includes(:tracker, :status).index_by(&:id)
      migrated_company_rows = migration_targets.empty? ? [] : Issue.visible(user).where(project_id: project.id,
        parent_id: migration_targets, tracker_id: COMPANY_TRACKER_ID).order(:id).pluck(:id, :parent_id)
      migrated_company_ids = migrated_company_rows.map(&:first)
      migrated_payment_rows = migrated_company_ids.empty? ? [] : Issue.visible(user).where(project_id: project.id,
        parent_id: migrated_company_ids, tracker_id: PAYMENT_TRACKER_ID).order(:id).pluck(:id, :parent_id)
      migrated_payment_ids = migrated_payment_rows.map(&:first)
      migrated_companies_by_target = migrated_company_rows.group_by { |_company_id, target_item_id| target_item_id.to_i }
      migrated_payments_by_company = migrated_payment_rows.group_by { |_payment_id, company_id| company_id.to_i }
      migrated_visible_companies = Issue.visible(user).where(id: migrated_company_ids).includes(:tracker, :status).index_by(&:id)
      migrated_visible_payments = Issue.visible(user).where(id: migrated_payment_ids).includes(:tracker, :status).index_by(&:id)

      work_rows = items.map do |item|
        item_run = migrated[item.id]
        item_payments = payments_by_item.fetch(item.id, 0)
        values = item_values.fetch(item.id, {})
        company_nodes = companies_by_item.fetch(item.id, []).filter_map do |company_id, _item_id|
          company_issue = visible_companies[company_id.to_i]
          next unless company_issue

          { issue: company_issue,
            payments: payments_by_company.fetch(company_id.to_i, []).filter_map { |payment_id, _company_id| visible_payments[payment_id.to_i] } }
        end
        migrated_issue_id = item_run && item_run['new_issue_id'].to_i
        migrated_company_nodes = if migrated_issue_id
                                   migrated_companies_by_target.fetch(migrated_issue_id, []).filter_map do |company_id, _target_item_id|
                                     company_issue = migrated_visible_companies[company_id.to_i]
                                     next unless company_issue

                                     { issue: company_issue,
                                       payments: migrated_payments_by_company.fetch(company_id.to_i, []).filter_map { |payment_id, _company_id| migrated_visible_payments[payment_id.to_i] } }
                                   end
                                 else
                                   []
                                 end
        {
          issue: item,
          general_number: display_number(number_fields_by_id[number_field_ids[0]], values[number_field_ids[0]]),
          sub_number: display_number(number_fields_by_id[number_field_ids[1]], values[number_field_ids[1]]),
          commitment: values[418].to_s,
          companies_count: company_counts.fetch(item.id, 0),
          payments_count: item_payments,
          companies: company_nodes,
          migrated_issue_id: migrated_issue_id,
          migrated_issue: migrated_issue_id && migrated_issues[migrated_issue_id],
          migrated_companies: migrated_company_nodes,
          migrated_general_number: item_run && display_number(number_fields_by_id[number_field_ids[0]], migrated_values.fetch(item_run['new_issue_id'].to_i, {})[number_field_ids[0]]),
          migrated_sub_number: item_run && display_number(number_fields_by_id[number_field_ids[1]], migrated_values.fetch(item_run['new_issue_id'].to_i, {})[number_field_ids[1]]),
          migrated_commitment: item_run && migrated_values.fetch(item_run['new_issue_id'].to_i, {})[418].to_s,
          migrated_at: item_run && item_run['created_at'],
          state: item_state(item, values, item_run, unpaid_field)
        }
      end

      overview_values = OVERVIEW_FIELDS.transform_values do |field_id|
        if [OVERVIEW_FIELDS[:annual_budget], OVERVIEW_FIELDS[:remaining_budget]].include?(field_id)
          decimal_amount(position.custom_field_value(field_id))
        else
          position.custom_field_value(field_id).to_s.to_i
        end
      end
      overview_values[:net_purchase_count] = overview_values[:purchase_count] - overview_values[:canceled_count]

      {
        position: position,
        tracker_id: config[:tracker_id],
        tracker: Tracker.find_by(id: config[:tracker_id]),
        budget_key: config[:budget_key],
        general_number: display_number(number_fields_by_id[number_field_ids[0]], config[:general_number]),
        sub_number: display_number(number_fields_by_id[number_field_ids[1]], config[:sub_number]),
        totals: SUMMARY_FIELDS.transform_values { |field_id| decimal_amount(position.custom_field_value(field_id)) },
        overview_values: overview_values,
        items: work_rows,
        counts: {
          items: work_rows.length,
          migrated: work_rows.count { |row| row[:state] == :migrated },
          fully_paid: work_rows.count { |row| row[:state] == :fully_paid },
          canceled: work_rows.count { |row| row[:state] == :canceled },
          remaining: work_rows.count { |row| row[:state] == :remaining },
          companies: company_ids.length,
          payments: payment_ids.length
        }
      }
    end

    def target_tracker_options(position)
      config = position_configuration(position)
      first_item = budget_work_items(matching_work_items(position, config[:tracker_id], config[:budget_key])).first
      first_item ? Configuration.amanat_tracker_candidates(first_item) : []
    end

    def target_position_options(position, target_tracker_id: nil)
      config = position_configuration(position)
      first_item = budget_work_items(matching_work_items(position, config[:tracker_id], config[:budget_key])).first
      first_item ? BudgetLineCatalog.entries(first_item, user: user, target_tracker_id: target_tracker_id) : []
    end

    private

    def position_tracker_id
      RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
    end

    def position_configuration(position)
      general_field, sub_field, = FieldIds.numbers
      {
        tracker_id: position.custom_field_value(TYPE_FIELD_ID).to_s.to_i,
        budget_key: position.custom_field_value(BUDGET_KEY_FIELD_ID).to_s.strip,
        general_number: position.custom_field_value(general_field).to_s,
        sub_number: position.custom_field_value(sub_field).to_s
      }
    end

    def number_fields
      FieldIds.numbers.first(2)
    end

    def matching_work_items(position, tracker_id, budget_key)
      return [] if tracker_id.zero?

      scope = Issue.visible(user).where(project_id: project.id, tracker_id: tracker_id)
      if RedmineMyRules::Configuration.tender_tracker_ids(:trust).include?(tracker_id)
        return [] if budget_key.empty?

        scope = scope.joins(:custom_values)
                     .where(custom_values: { custom_field_id: BUDGET_KEY_FIELD_ID, value: budget_key })
                     .distinct
      end
      scope.includes(:status, :tracker).order(:id).to_a
    end

    def budget_work_items(items)
      return [] if items.empty?

      ids = CustomValue.where(customized_type: 'Issue', customized_id: items.map(&:id),
        custom_field_id: BUDGET_WORK_ITEM_CLASS_FIELD_ID, value: BUDGET_WORK_ITEM_CLASS_VALUE).pluck(:customized_id).map(&:to_i).to_set
      items.select { |item| ids.include?(item.id.to_i) }
    end

    def display_number(field, stored_value)
      value = stored_value.to_s
      return value if value.empty? || !field&.respond_to?(:possible_values_options)

      option = Array(field.possible_values_options).find do |entry|
        key = entry.is_a?(Array) ? entry[1] : entry
        key.to_s == value
      end
      option ? (option.is_a?(Array) ? option[0].to_s : option.to_s) : value
    end

    def number_sort_key(value)
      normalized = value.to_s.tr('٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789').strip
      tokens = normalized.scan(/\d+|\D+/).map do |part|
        part.match?(/\A\d+\z/) ? [0, part.to_i] : [1, part.downcase]
      end
      [normalized.empty? ? 1 : 0, tokens]
    end

    def custom_values_by_issue(issue_ids, field_ids)
      return {} if issue_ids.empty? || field_ids.empty?

      CustomValue.where(customized_type: 'Issue', customized_id: issue_ids, custom_field_id: field_ids)
                 .order(:id).pluck(:customized_id, :custom_field_id, :value)
                 .group_by { |issue_id, _field_id, _value| issue_id.to_i }
                 .transform_values do |entries|
        entries.each_with_object({}) { |(_issue_id, field_id, value), result| result[field_id.to_i] = value }
      end
    end

    def migration_source_ids(issue_ids)
      migration_runs(issue_ids).keys.to_set
    end

    def migration_runs(issue_ids)
      return {} if issue_ids.empty? || !Issue.connection.data_source_exists?(MIGRATION_TABLE)

      connection = Issue.connection
      quoted_ids = issue_ids.map { |id| connection.quote(id) }.join(',')
      connection.select_all(
        "SELECT source_issue_id, new_issue_id, created_at FROM #{connection.quote_table_name(MIGRATION_TABLE)} " \
        "WHERE source_issue_id IN (#{quoted_ids})"
      ).to_a.index_by { |row| row['source_issue_id'].to_i }
    end

    def migration_run_details(issue_ids)
      return {} if issue_ids.empty? || !Issue.connection.data_source_exists?(MIGRATION_TABLE)

      connection = Issue.connection
      quoted_ids = issue_ids.map { |id| connection.quote(id) }.join(',')
      connection.select_all(
        "SELECT source_issue_id, new_issue_id, created_at, report_json, reversal_json FROM #{connection.quote_table_name(MIGRATION_TABLE)} " \
        "WHERE source_issue_id IN (#{quoted_ids})"
      ).to_a.index_by { |row| row['source_issue_id'].to_i }
    end

    # Trust trackers are Amanat destinations. Resolve them back to their
    # original work items before applying budget classification and status
    # eligibility rules in the project screens.
    def migration_run_details_by_target(issue_ids)
      return {} if issue_ids.empty? || !Issue.connection.data_source_exists?(MIGRATION_TABLE)

      connection = Issue.connection
      quoted_ids = issue_ids.map { |id| connection.quote(id) }.join(',')
      connection.select_all(
        "SELECT source_issue_id, new_issue_id, created_at, report_json, reversal_json FROM #{connection.quote_table_name(MIGRATION_TABLE)} " \
        "WHERE new_issue_id IN (#{quoted_ids})"
      ).to_a.index_by { |row| row['new_issue_id'].to_i }
    end

    def parse_run_report(run_json)
      JSON.parse(run_json.to_s.presence || '{}')
    rescue JSON::ParserError
      {}
    end

    # Migration reversal snapshots retain the source custom fields as they
    # were before financial values were cleared during migration.
    def pre_migration_custom_values(run, issue_id)
      return nil unless run && run['reversal_json'].present?

      payload = JSON.parse(run['reversal_json'])
      rows = payload.dig('before', 'custom_values')
      return nil unless rows.is_a?(Array)

      rows.each_with_object({}) do |row, values|
        next unless row['customized_id'].to_i == issue_id.to_i
        next unless row['custom_field_id'].present?

        values[row['custom_field_id'].to_i] = row['value']
      end
    rescue JSON::ParserError, TypeError
      nil
    end

    def migration_financial_snapshots(issue_ids)
      return {} if issue_ids.empty? || !Issue.connection.data_source_exists?('amanat_migration_financial_snapshots')

      connection = Issue.connection
      quoted_ids = issue_ids.map { |id| connection.quote(id) }.join(',')
      rows = connection.select_all(
        "SELECT source_issue_id, financial_values_json FROM #{connection.quote_table_name('amanat_migration_financial_snapshots')} " \
        "WHERE source_issue_id IN (#{quoted_ids})"
      ).to_a
      rows.each_with_object({}) do |row, snapshots|
        parsed = begin
          JSON.parse(row['financial_values_json'].to_s.presence || '{}')
        rescue JSON::ParserError
          {}
        end
        snapshots[row['source_issue_id'].to_i] = parsed
      end
    end

    def decision_field_definitions
      {
        number: IssueCustomField.find_by(id: 7),
        year: IssueCustomField.find_by(id: 9),
        classification: IssueCustomField.find_by(id: 8)
      }
    end

    # Exact money value for display and comparison: BigDecimal rounded to three
    # places. Blank or unparsable text counts as zero, like String#to_f did.
    def decimal_amount(value)
      (DecimalValue.parse(value) || BigDecimal('0')).round(3)
    end

    def fully_paid?(unpaid_value, status)
      return false unless decimal_amount(unpaid_value).zero?

      name = Configuration.normalize_status_name(status&.name)
      name.include?('مسدد كلي') || name.include?('تسديد كلي') || name.include?('مكتمل')
    end

    def item_state(issue, values, migration, unpaid_field)
      return :fully_paid if issue.status_id.to_i == ITEM_FULLY_PAID_STATUS_ID || fully_paid?(values[unpaid_field], issue.status)
      return :canceled if issue.status_id.to_i == ITEM_CANCELED_STATUS_ID
      return :migrated if migration || issue.status_id.to_i == ITEM_MIGRATED_STATUS_ID

      :remaining
    end
  end
end
