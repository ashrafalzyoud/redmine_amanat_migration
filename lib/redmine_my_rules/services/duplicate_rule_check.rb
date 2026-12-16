# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Read-only. My Rules replaces the redmine_custom_workflows plugin by running the
    # same scripts itself. If that plugin is still installed with active workflows of
    # the same names, every save runs the rule twice (two deductions, two rollups).
    # By default this only reports the overlap. With the setting
    # duplicate_rule_policy = skip_my_rules, My Rules itself skips a rule while a
    # Custom Workflows rule of the same name is active, so the rule runs once.
    # It never deactivates or edits anything in Custom Workflows.
    module DuplicateRuleCheck
      module_function

      POLICY_SKIP = 'skip_my_rules'
      CACHE_SECONDS = 30

      JOIN_TABLE = 'custom_workflows_projects'
      # Custom Workflows names that differ from the My Rules name for the same rule.
      ALIASES = {
        'تدقيق مبالغ شركة ودفعة عطاءات لعدم التجاوز' => ['التحقق المالي للتسديد والأمانات والشركات والدفعات'],
        'مسدد عطاء جديد' => ['طريقة احتساب مسدد العطاءات'],
        'مرفوع لتسديد جديد' => ['طريقة مرفوع تسديد عطاءات'],
        'محال جديد' => ['طريقة احتساب احالة العطاء']
      }.freeze
      WATCHER_NAME = /watcher/i.freeze
      WATCHER_RULE_KEYS = %w[018_85c4d3e2 018_procurement_assignment].freeze

      # A trailing " v2" marks the faster copy of a Custom Workflows rule; it is the same rule.
      def normalize(name)
        name.to_s.gsub(/[[:space:]]+/, ' ').strip.sub(/ v2\z/i, '').strip
      end

      def model
        return unless Object.const_defined?('CustomWorkflow')

        klass = Object.const_get('CustomWorkflow')
        columns = klass.respond_to?(:column_names) ? klass.column_names : []
        columns.include?('name') ? klass : nil
      rescue StandardError
        nil
      end

      def my_rule_names
        WorkflowRunner::MANIFEST.to_h { |item| [normalize(item.fetch('name')), item.fetch('name')] }
      end

      # { status: :not_installed }
      # { status: :ok, active_custom_workflows: n }
      # { status: :overlap, overlaps: [names...], active_custom_workflows: n }
      # { status: :unknown, error: "..." }
      def call
        klass = model
        return { status: :not_installed } unless klass

        scope = klass.column_names.include?('active') ? klass.where(active: true) : klass.all
        active = scope.pluck(:name).map { |n| normalize(n) }.reject(&:empty?)
        mine = my_rule_names
        overlaps = (active & mine.keys).map { |n| mine[n] }.sort
        status = overlaps.empty? ? :ok : :overlap
        { status: status, overlaps: overlaps, active_custom_workflows: active.size }
      rescue StandardError => e
        { status: :unknown, error: "#{e.class}: #{e.message}" }
      end

      # Financial fields whose values an old Custom Workflows script can change.
      # A script that mentions one of them can write money without going through
      # My Rules' checks, even when its name matches no My Rules rule.
      def financial_field_ids
        ids = %i[observed referral paid unpaid submitted savings].map { |role| Configuration.tender_field_id(role) }
        ids += [454, 456, 458, 459, 460, 465, 468, 488]
        ids.uniq
      end

      # Read-only. Active Custom Workflows whose script text mentions a financial
      # field id and whose name is NOT one of My Rules' rules (those are already
      # reported by `call`). [{ name:, fields: [ids] }], never raises.
      def field_overlaps
        klass = model
        return [] unless klass && klass.column_names.include?('script')

        scope = klass.column_names.include?('active') ? klass.where(active: true) : klass.all
        mine = my_rule_names.keys
        ids = financial_field_ids
        scope.pluck(:name, :script).filter_map do |name, script|
          next if mine.include?(normalize(name))

          found = ids.select { |id| script.to_s.match?(/(?<![\d])#{id}(?![\d])/) }
          { name: normalize(name), fields: found } unless found.empty?
        end
      rescue StandardError
        []
      end

      def policy
        Configuration.setting('duplicate_rule_policy').to_s == POLICY_SKIP ? POLICY_SKIP : 'warn'
      rescue StandardError
        'warn'
      end

      # Normalised names of active Custom Workflows, cached for a short time so a
      # save does not query on every rule. Empty when the plugin is absent.
      def active_names
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        cached = @active_names_cache
        return cached[:names] if cached && now - cached[:at] < CACHE_SECONDS

        klass = model
        names = if klass
                  scope = klass.column_names.include?('active') ? klass.where(active: true) : klass.all
                  scope.pluck(:name).map { |n| normalize(n) }.reject(&:empty?)
                else
                  []
                end
        @active_names_cache = { names: names.freeze, at: now }
        names
      rescue StandardError
        []
      end

      def reset_cache!
        @active_names_cache = nil
        @scope_index_cache = nil
        @skip_logged = nil
      end

      # My Rules names covered by one Custom Workflows rule name.
      def my_rule_names_for(custom_name)
        n = normalize(custom_name)
        names = [n] + Array(ALIASES.transform_keys { |k| normalize(k) }[n]).map { |x| normalize(x) }
        if custom_name.to_s.match?(WATCHER_NAME)
          by_key = WorkflowRunner::MANIFEST.to_h { |item| [item.fetch('key'), normalize(item.fetch('name'))] }
          names += WATCHER_RULE_KEYS.filter_map { |k| by_key[k] }
        end
        names.uniq
      end

      # { my_rule_name => { all: bool, ids: Set } } of active Custom Workflows,
      # cached briefly. Without the project columns a rule counts as global.
      def scope_index
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        cached = @scope_index_cache
        return cached[:index] if cached && now - cached[:at] < CACHE_SECONDS

        index = build_scope_index
        @scope_index_cache = { index: index, at: now }
        index
      end

      def build_scope_index
        klass = model
        return {} unless klass

        scope = klass.column_names.include?('active') ? klass.where(active: true) : klass.all
        scoped = klass.column_names.include?('is_for_all') && klass.respond_to?(:connection) &&
                 klass.connection.table_exists?(JOIN_TABLE)
        rows = scoped ? scope.pluck(:id, :name, :is_for_all) : scope.pluck(:name).map { |n| [nil, n, true] }
        links = Hash.new { |h, k| h[k] = [] }
        if scoped
          klass.connection.select_rows("SELECT custom_workflow_id, project_id FROM #{JOIN_TABLE}").each { |wid, pid| links[wid.to_i] << pid.to_i }
        end
        index = {}
        rows.each do |id, name, for_all|
          my_rule_names_for(name).each do |rule_name|
            entry = (index[rule_name] ||= { all: false, ids: Set.new })
            if for_all || !scoped
              entry[:all] = true
            else
              entry[:ids].merge(links[id.to_i])
            end
          end
        end
        index
      rescue StandardError
        {}
      end

      # True when My Rules must not run this rule because Custom Workflows runs it.
      # With a project id, only a Custom Workflows rule that applies to that project counts.
      def skip?(rule_name, project_id = nil)
        return false unless policy == POLICY_SKIP

        entry = scope_index[normalize(rule_name)]
        skipped = !entry.nil? && (project_id.nil? || project_id.to_i <= 0 || entry[:all] || entry[:ids].include?(project_id.to_i))
        log_skip_once(rule_name) if skipped
        skipped
      rescue StandardError
        false
      end

      def log_skip_once(rule_name)
        @skip_logged ||= {}
        return if @skip_logged[rule_name]

        @skip_logged[rule_name] = true
        Rails.logger.warn("[redmine_my_rules][duplicate_rules] skipped '#{rule_name}': an active Custom Workflows rule with the same name runs it")
      end

      # One log line per process at boot; never raises.
      def warn_once
        return if @warned

        @warned = true
        result = call
        return unless result[:status] == :overlap
        return Rails.logger.info("[redmine_my_rules][duplicate_rules] policy=skip_my_rules: #{result[:overlaps].size} overlapping rule(s) run only from Custom Workflows") if policy == POLICY_SKIP

        Rails.logger.error("[redmine_my_rules][duplicate_rules] #{result[:overlaps].size} rule(s) exist and are ACTIVE in both My Rules " \
                           "and Custom Workflows and will run twice per save: #{result[:overlaps].first(10).inspect}. " \
                           'Deactivate the Custom Workflows copies after verifying My Rules.')
      rescue StandardError
        nil
      end
    end
  end
end
