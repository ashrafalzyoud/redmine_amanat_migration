# frozen_string_literal: true

namespace :redmine_my_rules do
  desc 'Seed per-project workflow selections from the original Custom Workflows export'
  task seed_project_rules: :environment do
    settings = RedmineMyRules::ProjectRuleSettings.data.deep_dup
    force = ENV['FORCE'].to_s == '1'

    if settings['source_projects_seeded_v3'] && !force
      puts 'Project workflow selections were already initialized; use FORCE=1 to merge the exported selections again.'
      next
    end

    project_rules = settings['project_rules'] ||= {}
    projects_to_enable = Hash.new { |hash, project_id| hash[project_id] = [] }
    previously_seeded = settings['source_projects_seeded_v1'] || settings['source_projects_seeded_v2']
    topic_modules = {
      'tenders' => 'tenders',
      'advances' => 'advances',
      'direct_purchase' => 'direct_purchase',
      'procurement' => 'procurement',
      'shared' => 'shared_rules'
    }

    RedmineMyRules::WorkflowRunner::MANIFEST.each do |workflow|
      next if workflow.fetch('observable') == 'contact'

      module_names = workflow.fetch('events', {}).filter_map do |_event, relative_path|
        next unless RedmineMyRules::WorkflowRunner.script_enabled?(workflow, relative_path)

        topic_modules.fetch(RedmineMyRules::WorkflowRunner.script_topic(workflow, relative_path), 'shared_rules')
      end.uniq
      workflow.fetch('source_projects', []).each do |project_id|
        project_key = project_id.to_s
        if force || !previously_seeded
          selected = Array(project_rules[project_key]).map(&:to_s)
          project_rules[project_key] = (selected | [workflow.fetch('key')])
        end
        projects_to_enable[project_id.to_i] |= module_names
      end
    end

    Project.where(id: projects_to_enable.keys).find_each do |project|
      enabled_modules = project.enabled_module_names.map(&:to_s)
      enabled_modules -= ['my_rules']
      project.enabled_module_names = enabled_modules | projects_to_enable.fetch(project.id, [])
    end

    settings['source_projects_seeded_v3'] = true
    RedmineMyRules::ProjectRuleSettings.replace_data(settings)
    puts "Seeded workflow selections for #{project_rules.size} projects. Existing manual selections were preserved."
    puts 'FORCE=1 merged exported rules again.' if force
  end

  desc 'Read-only audit: compare stored financial totals with what the rollup rules would compute. ' \
       'PROJECT_ID=1,2 (default: projects with the plugin rules enabled) LIMIT=n OUT=file.csv'
  task audit_totals: :environment do
    require 'csv'

    project_ids = ENV['PROJECT_ID'].to_s.split(',').map(&:to_i).reject(&:zero?)
    project_ids = RedmineMyRules::ProjectRuleSettings.data.fetch('project_rules', {}).keys.map(&:to_i) if project_ids.empty?
    limit = ENV['LIMIT'].to_i
    findings = {}
    checked = 0
    runner = RedmineMyRules::WorkflowRunner
    rollups = RedmineMyRules::Rules::Rollups::FinancialRollups
    within_limit = -> { limit.zero? || checked < limit }

    # One representative child per parent: the rollup sums all siblings anyway.
    representatives = lambda do |tracker_ids|
      ids = Issue.where(project_id: project_ids, tracker_id: tracker_ids).where.not(parent_id: nil)
                 .group(:parent_id).minimum(:id).values
      Issue.where(id: ids).includes(:project)
    end

    runner::ROLLUP_WORKFLOWS.each do |workflow_name|
      trackers = rollups.audit_trackers(workflow_name)
      next if trackers.empty?

      representatives.call(trackers).find_each do |issue|
        break unless within_limit.call
        next unless runner.enabled_for_workflow_name?(workflow_name, issue)

        checked += 1
        rollups.audit(issue, workflow_name).each do |finding|
          findings[[finding[:workflow], finding[:parent_id], finding[:field_id]]] = finding.merge(trigger_issue_id: issue.id)
        end
      end
    end

    # The six financial fields on the tender, written from its settlement/trust children.
    tender_trackers = RedmineMyRules::Configuration.tender_tracker_ids(:settlement) +
                      RedmineMyRules::Configuration.tender_tracker_ids(:trust)
    representatives.call(tender_trackers).find_each do |issue|
      break unless within_limit.call
      next unless issue.project&.module_enabled?('tenders')

      checked += 1
      rollups.audit_tender_totals(issue).each do |finding|
        findings[[finding[:workflow], finding[:parent_id], finding[:field_id]]] = finding.merge(trigger_issue_id: issue.id)
      end
    end

    rows = findings.values.sort_by { |f| [f[:parent_id], f[:field_id]] }
    puts "Checked #{checked} parent/rule groups in #{project_ids.size} project(s); #{rows.size} mismatch(es). Nothing was modified."
    puts 'Not covered: financial position 184 and annual reserve 212.'
    rows.each do |f|
      puts "parent ##{f[:parent_id]} field #{f[:field_id]} (#{f[:workflow]}, level #{f[:level]}): stored=#{f[:stored].inspect} expected=#{f[:expected]} via ##{f[:trigger_issue_id]}"
    end
    if ENV['OUT'].present?
      CSV.open(ENV['OUT'], 'w') do |csv|
        csv << %w[parent_id field_id workflow level stored expected trigger_issue_id]
        rows.each { |f| csv << [f[:parent_id], f[:field_id], f[:workflow], f[:level], f[:stored], f[:expected], f[:trigger_issue_id]] }
      end
      puts "Wrote #{ENV['OUT']}"
    end
  end

  desc 'Alias of redmine_my_rules:audit_totals (read-only rollup audit)'
  task audit_tender_rollups: :audit_totals
  desc 'Read-only audit of financial positions (184) and annual reserves (212): stored values vs. a fresh ' \
       'calculation. PROJECT_ID=1,2 (default: all projects with the tenders/advances/direct_purchase modules) ' \
       'LIMIT=n OUT=file.csv'
  task audit_positions: :environment do
    require 'csv'

    project_ids = ENV['PROJECT_ID'].to_s.split(',').map(&:to_i).reject(&:zero?)
    if project_ids.empty?
      project_ids = Project.all.select { |p| %w[tenders advances direct_purchase].any? { |m| p.module_enabled?(m) } }.map(&:id)
    end
    limit = ENV['LIMIT'].to_i
    audit = RedmineMyRules::Services::PositionAudit
    position_tracker = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
    reserve_tracker = RedmineMyRules::Configuration.id(:trackers, :tender_annual_reserve)
    rows = []
    checked = 0

    { position: position_tracker, reserve: reserve_tracker }.each do |kind, tracker_id|
      Issue.where(project_id: project_ids, tracker_id: tracker_id).order(:id).find_each do |issue|
        break if limit.positive? && checked >= limit

        checked += 1
        audit.audit_issue(issue, kind).each do |finding|
          rows << finding.merge(kind: kind, issue_id: issue.id, project_id: issue.project_id)
        end
      end
    end

    puts "Checked #{checked} position/reserve issue(s) in #{project_ids.size} project(s); #{rows.size} mismatching field(s). Nothing was modified."
    rows.each do |f|
      puts "#{f[:kind]} ##{f[:issue_id]} (project #{f[:project_id]}) field #{f[:field_id]}: stored=#{f[:stored].to_s('F')} expected=#{f[:expected].to_s('F')}"
    end
    if ENV['OUT'].present?
      CSV.open(ENV['OUT'], 'w') do |csv|
        csv << %w[kind issue_id project_id field_id stored expected]
        rows.each { |f| csv << [f[:kind], f[:issue_id], f[:project_id], f[:field_id], f[:stored].to_s('F'), f[:expected].to_s('F')] }
      end
      puts "Wrote #{ENV['OUT']}"
    end
  end

end
