# frozen_string_literal: true
require 'json'
require 'yaml'
require_relative 'field_ids'
module RedmineAmanatMigration
  class Error < StandardError; end
  class StalePreview < Error; end
  class ConfigurationError < Error; end

  module Configuration
    module_function

    # Names are merely exact (Arabic-normalized) FALLBACKS. Explicit status
    # selection in plugin configuration always wins. No status is created.
    DEFAULT_STATUS_NAMES = {
      'item_migrated_status_id' => ['مرحل أمانات'],
      'company_migrated_status_id' => ['مرحل أمانات شركة'],
      'company_fully_paid_status_id' => ['تسديد كلي للشركة']
    }.freeze
    DEFAULT_CLOSED_PAYMENT_STATUS_NAMES = ['سددت المعاملة'].freeze
    SITE_STATUS_IDS = YAML.load_file(File.expand_path('../../config/ids.yml', __dir__)).fetch('statuses').transform_values(&:to_i).freeze
    STATUS_LABELS = {
      'item_migrated_status_id' => 'مرحل أمانات (البند القديم)',
      'company_migrated_status_id' => 'مرحل أمانات شركة (الشركة القديمة)',
      'company_fully_paid_status_id' => 'تسديد كلي للشركة (الشركة القديمة)'
    }.freeze

    def options
      Setting.plugin_redmine_amanat_migration || {}
    end

    # Confirmed by the Redmine administrator for THIS installation:
    # the savings amount is IssueCustomField #295. Do not resolve it by its
    # translated/duplicate label; do not depend on stale saved plugin options.
    # Default 295; overridable through FieldIds (setting field_id_savings).
    def savings_field_id(_settings = options)
      savings_id = FieldIds[:savings]
      field = IssueCustomField.find_by(id: savings_id)
      unless field
        raise ConfigurationError, "حقل الوفر المالي المؤكد (##{savings_id}) غير موجود كحقل Issue مخصص في قاعدة البيانات. تحقق من الحقل قبل الترحيل."
      end
      if field.multiple?
        raise ConfigurationError, "حقل الوفر المالي (##{savings_id}) متعدد القيم ولا يمكن تصفيره بشكل آمن."
      end
      savings_id
    end

    def on?(settings = options)
      settings['enabled'].to_s == '1'
    end

    def role_allowed?(user, project, settings = options)
      return false unless on?(settings)
      return true if user.admin?
      user.allowed_to?(:perform_amanat_migration, project)
    end

    def id(key, settings = options)
      val = settings[key].to_s.strip
      raise ConfigurationError, "إعداد #{key} غير محدد" unless val.match?(/\A[1-9]\d*\z/)
      val.to_i
    end

    def optional_id(key, settings = options)
      raw = settings[key].to_s.strip
      return nil if raw.empty?
      raise ConfigurationError, "رقم #{key} غير صحيح" unless raw.match?(/\A[1-9]\d*\z/)
      raw.to_i
    end

    def normalize_status_name(name)
      name.to_s.gsub(/[\u064B-\u065F\u0670\u0640]/, '')
          .tr('إأآٱ', 'ا').gsub(/\s+/, ' ').strip.downcase
    end

    def matches_named_statuses(names)
      normalized = names.map { |name| normalize_status_name(name) }
      IssueStatus.order(:id).select { |s| normalized.include?(normalize_status_name(s.name)) }
    end

    # With strict:false the issue action must remain safe to render, even
    # during initial setup. Execution uses strict:true and refuses ambiguity.
    def status_id_for(key, settings = options, strict: true)
      selected = optional_id(key, settings)
      if selected
        if IssueStatus.exists?(selected)
          return selected
        end
        raise ConfigurationError, "الحالة المحددة لـ#{STATUS_LABELS.fetch(key)} (ID #{selected}) لم تعد موجودة. اختر الحالة الصحيحة من تكوين البلجن." if strict
        return nil
      end
      site_key = {'item_migrated_status_id' => 'item_migrated', 'company_fully_paid_status_id' => 'company_fully_paid'}[key]
      site_id = site_key && SITE_STATUS_IDS[site_key]
      return site_id if site_id && IssueStatus.exists?(site_id)
      names = DEFAULT_STATUS_NAMES.fetch(key)
      matches = matches_named_statuses(names)
      if matches.length == 1
        return matches.first.id
      end
      return nil unless strict

      if matches.empty?
        raise ConfigurationError, "حالة «#{STATUS_LABELS.fetch(key)}» غير موجودة بالاسم المتوقع. أضفها يدوياً من إدارة Redmine ← حالات التذاكر، أو اختر الحالة الموجودة من تكوين البلجن، ثم احفظ الإعدادات."
      end
      raise ConfigurationError, "وُجدت عدة حالات باسم «#{STATUS_LABELS.fetch(key)}». اختر الحالة المطلوبة صراحةً من تكوين البلجن."
    end

    def child_matches_role?(issue, key, settings = options)
      tracker = optional_id(key, settings)
      tracker.nil? || issue.tracker_id == tracker
    end

    def excluded_company_status_ids(settings = options)
      configured_paid = status_id_for('company_fully_paid_status_id', settings, strict: false)
      site_ids = %w[company_fully_paid company_terminated].filter_map do |key|
        id = SITE_STATUS_IDS[key]
        id if id && IssueStatus.exists?(id)
      end
      (site_ids + [configured_paid].compact).uniq
    end

    def canceled_payment_status_ids
      id = SITE_STATUS_IDS['payment_canceled']
      id && IssueStatus.exists?(id) ? [id] : []
    end

    def tender_parent?(parent, settings = options)
      return false unless parent
      tender_tracker = optional_id('tender_tracker_id', settings)
      return false if tender_tracker && parent.tracker_id != tender_tracker
      # Out of the box: only DIRECT children of ROOT tender are work items.
      # An explicitly selected distinct tender tracker may represent a nested tender.
      return true if tender_tracker && settings['allow_nested_tenders'].to_s == '1'
      parent.parent_id.nil?
    end

    # Legacy optional tracker/kind settings are ignored UNTIL the administrator
    # explicitly enables advanced filtering; prior saved values must not hide
    # most work items after upgrading from v0.9.1.
    def advanced_filter?(settings = options)
      settings['advanced_item_filters'].to_s == '1'
    end

    def item_kind_matches?(issue, settings = options)
      return true unless advanced_filter?(settings)
      field_id = optional_id('item_kind_custom_field_id', settings)
      expected = settings['item_kind_value'].to_s.strip
      return true if field_id.nil? && expected.empty?
      return false if field_id.nil? || expected.empty?
      actual = issue.custom_field_value(field_id)
      Array(actual).map { |v| v.to_s.strip }.include?(expected)
    end

    def already_migrated?(issue)
      return false unless defined?(Issue) && Issue.respond_to?(:connection)
      return false unless Issue.connection.data_source_exists?('amanat_migration_runs')
      Issue.connection.select_value(
        "SELECT 1 FROM #{Issue.connection.quote_table_name('amanat_migration_runs')} " \
        "WHERE source_issue_id=#{Issue.connection.quote(issue.id)} OR new_issue_id=#{Issue.connection.quote(issue.id)} LIMIT 1"
      ) != nil
    end

    def eligible_item?(issue, settings = options)
      # Cheapest checks first: this runs on every issue page. The database
      # lookups (parent, run table) only happen for plausible candidates.
      return false unless issue && on?(settings) && issue.parent_id
      return false if existing_amanat_item?(issue, settings)
      migrated_status = status_id_for('item_migrated_status_id', settings, strict: false)
      return false if migrated_status && issue.status_id == migrated_status
      return false if issue.status_id.to_i == SITE_STATUS_IDS['item_migrated']
      return false if [SITE_STATUS_IDS['item_fully_paid'], SITE_STATUS_IDS['item_canceled']].include?(issue.status_id.to_i)
      if advanced_filter?(settings)
        selected_tracker = optional_id('item_tracker_id', settings)
        return false if selected_tracker && issue.tracker_id != selected_tracker
      end
      return false unless tender_parent?(issue.parent, settings)
      return false unless item_kind_matches?(issue, settings)
      return false if already_migrated?(issue)
      true
    end

    # A new Amanat issue must not itself be offered for another migration,
    # including when someone previously copied it outside this plugin.
    # Core Redmine issue "Tracker" is issues.tracker_id, NOT a custom field.
    # Resolve only within the issue's PROJECT to avoid assigning unavailable
    # trackers; do not infer a specific "Amanat 2026 / Amanat 2027" when several exist.
    def amanat_tracker_name?(name)
      normalize_status_name(name).match?(/\Aامانات(?:\z|[\s_\-:])/)
    end

    # Available destinations are active trust trackers attached to the
    # selected work item's project and explicitly enabled in My Rules settings.
    # Do not infer eligibility from a tracker name: that can expose unrelated
    # work items such as the management financial-position tracker.
    def amanat_tracker_candidates(issue)
      project_trackers = issue.project.trackers.to_a
      trust_tracker_ids = if defined?(RedmineMyRules::Configuration)
                            RedmineMyRules::Configuration.tender_tracker_ids(:trust)
                          else
                            []
                          end
      project_trackers.select { |tracker| trust_tracker_ids.include?(tracker.id) }
                      .sort_by { |tracker| [tracker.name.to_s, tracker.id] }
    end

    # One candidate: automatic. More than one: require an explicit ID chosen by
    # the user on the intermediate form. No fuzzy guessing or global settings.
    # This is checked again under the migration lock to prevent stale choices.
    def amanat_tracker_for(issue, settings = options, strict: true)
      matches = amanat_tracker_candidates(issue)
      selected = settings.fetch('selected_amanat_tracker_id', nil).to_s.strip
      if selected != ''
        chosen = matches.find { |tracker| tracker.id.to_s == selected }
        return chosen if chosen
        raise ConfigurationError, 'نوع الأمانات المختار غير متاح في مشروع البند الحالي. اختر نوعاً من القائمة بعد تحديث الصفحة.'
      end
      return matches.first if matches.one?
      return nil unless strict

      if matches.empty?
        raise ConfigurationError, 'لم أجد Tracker أمانات مفعّلاً في مشروع البند الحالي. فعّل Tracker الأمانات الصحيح في إعدادات هذا المشروع، وليس في إعدادات البلجن العامة.'
      end
      raise ConfigurationError, 'يوجد أكثر من نوع أمانات في المشروع؛ اختر نوع الأمانات من القائمة قبل تنفيذ الترحيل.'
    end

    AMANAT_GENERIC_WORDS = %w[امانات امانة امانات_ بند بنود تسديد عطاء عطاءات مشروع مشاريع
                              شركة شركات عمل اعمال للترحيل الترحيل الخاص الخاصة الخاصة_].freeze

    def purpose_tokens(value)
      normalize_status_name(value).gsub(/[^\p{L}\p{N}]+/u, ' ').split.map do |word|
        word.start_with?('ال') && word.length > 4 ? word.delete_prefix('ال') : word
      end.reject do |token|
        AMANAT_GENERIC_WORDS.include?(token) || token.size < 3
      end.uniq
    end

    def matching_amanat_tracker(trackers, context)
      # Prefer a distinctive full phrase in the selected tender/issue's names,
      # using the project name only as a weak tie breaker.
      context_tokens = context.map { |entry| purpose_tokens(entry) }
      scores = trackers.map do |tracker|
        specific = purpose_tokens(tracker.name)
        score = if specific.empty?
                  0
                else
                  context_tokens.each_with_index.sum do |tokens, index|
                    matching = specific.count { |part| tokens.include?(part) }
                    importance = index == 0 ? 5 : index == 1 ? 4 : index == 2 ? 3 : 1
                    matching.zero? ? 0 : importance * matching * (matching == specific.length ? 3 : 1)
                  end
                end
        [tracker, score]
      end
      highest = scores.map(&:last).max.to_i
      return nil unless highest.positive?
      winners = scores.select { |(_tracker, score)| score == highest }
      winners.one? ? winners.first.first : nil
    end

    # Hide the action on already-migrated originals and on Amanat targets,
    # including Amanat issues created outside the plugin.
    def existing_amanat_item?(issue, settings = options)
      target = optional_id('amanat_target_tracker_id', settings)
      return true if target && issue.tracker_id == target
      tracker = issue.respond_to?(:tracker) ? issue.tracker : nil
      amanat_tracker_name?(tracker&.name)
    rescue StandardError
      # A broken optional configuration should not break the issue page.
      false
    end

    def closed_statuses(settings = options)
      raw = settings.fetch('closed_payment_status_ids', '').to_s.strip
      if raw.empty?
        site_closed_ids = %w[paid payment_canceled].filter_map do |key|
          id = SITE_STATUS_IDS[key]
          id if id && IssueStatus.exists?(id)
        end
        return site_closed_ids unless site_closed_ids.empty?
        matches = matches_named_statuses(DEFAULT_CLOSED_PAYMENT_STATUS_NAMES)
        return [matches.first.id] if matches.length == 1
        raise ConfigurationError, 'لا يوجد تحديد واضح لحالة الدفعات المغلقة «سددت المعاملة». اختر IDs حالات الدفعات المغلقة من إعدادات البلجن (مثلاً 7,11).' if matches.empty?
        raise ConfigurationError, 'يوجد أكثر من حالة مغلقة بنفس الاسم. اختر IDs الحالات المغلقة من إعدادات البلجن.'
      end
      ids = raw.split(/[\s,،;]+/).reject(&:empty?)
      raise ConfigurationError, 'صيغة IDs الدفعات المغلقة غير صحيحة' unless ids.all? { |x| x.match?(/\A[1-9]\d*\z/) }
      site_closed_ids = %w[paid payment_canceled].filter_map do |key|
        id = SITE_STATUS_IDS[key]
        id if id && IssueStatus.exists?(id)
      end
      (ids.map(&:to_i) + site_closed_ids).uniq
    end

    def validated_closed_statuses(settings)
      ids = closed_statuses(settings)
      found = ids.select { |id| IssueStatus.exists?(id) }
      missing = ids - found
      raise ConfigurationError, "حالات الدفعات غير موجودة: #{missing.join(', ')}" if ids.empty? || missing.any?
      ids
    end

    def validate!(settings = options, required_status_keys: DEFAULT_STATUS_NAMES.keys, require_closed_payment_statuses: true)
      raise ConfigurationError, 'البلجن غير مفعل من صفحة الإعدادات' unless on?(settings)
      %w[tender_tracker_id company_tracker_id payment_tracker_id].each do |key|
        selected = optional_id(key, settings)
        raise ConfigurationError, "Tracker #{selected} غير موجود" if selected && !Tracker.exists?(selected)
      end
      if advanced_filter?(settings)
        selected = optional_id('item_tracker_id', settings)
        raise ConfigurationError, "Tracker بند العمل ##{selected} غير موجود" if selected && !Tracker.exists?(selected)
        kind = optional_id('item_kind_custom_field_id', settings)
        raise ConfigurationError, "حقل نوع البند ##{kind} غير موجود" if kind && !IssueCustomField.exists?(kind)
        if kind && settings['item_kind_value'].to_s.strip.empty?
          raise ConfigurationError, 'حدّد قيمة نوع البند في تكوين البلجن أو أزل اختيار الحقل'
        end
        if !kind && !settings['item_kind_value'].to_s.strip.empty?
          raise ConfigurationError, 'اختر حقل نوع البند من التكوين مع القيمة المطلوبة'
        end
      end
      required_status_keys.each { |key| status_id_for(key, settings) }
      validated_closed_statuses(settings) if require_closed_payment_statuses
      max = settings.fetch('max_tree_nodes', '10000').to_i
      raise ConfigurationError, 'الحد الأقصى للعقد يجب أن يكون بين 1 و100000' unless max.between?(1, 100_000)
      extra_links(settings)
      true
    end

    # Include the five site fields even when stored as text, plus all numeric
    # issue fields. Extra text-based amounts can be explicitly opted in by ID.
    def financial_fields(settings = options)
      raw = settings.fetch('additional_financial_field_ids', '').to_s.strip
      tokens = raw.split(/[\s,،;]+/).reject(&:empty?)
      unless tokens.all? { |v| v.match?(/\A[1-9]\d*\z/) }
        raise ConfigurationError, 'أرقام الحقول المالية الإضافية غير صحيحة'
      end
      ids = Planner::FIELDS.values + tokens.map(&:to_i)
      fields = IssueCustomField.order(:name).select do |field|
        ids.include?(field.id) || %w[int float].include?(field.field_format)
      end
      missing = tokens.map(&:to_i) - fields.map(&:id)
      raise ConfigurationError, "حقول مالية إضافية غير موجودة: #{missing.join(', ')}" if missing.any?
      invalid = fields.select { |f| f.multiple? || !%w[int float string].include?(f.field_format) }
      raise ConfigurationError, "حقول مالية غير مناسبة: #{invalid.map(&:id).join(', ')}" if invalid.any?
      fields
    end

    def financial_rules(settings = options)
      encoded = settings['item_financial_rules_json'].to_s
      begin
        raw = encoded.empty? ? settings.fetch('item_financial_rules', {}) : JSON.parse(encoded)
      rescue JSON::ParserError
        raise ConfigurationError, 'تعذر قراءة القواعد المالية المحفوظة؛ صيغة JSON غير صحيحة'
      end
      raise ConfigurationError, 'بنية القواعد المالية غير صحيحة' unless raw.is_a?(Hash)
      return {} if raw.empty?
      ids = financial_fields(settings).map { |f| f.id.to_s }
      raw.each do |scenario, sides|
        unless Planner::CASES.key?(scenario.to_sym) && sides.is_a?(Hash)
          raise ConfigurationError, 'حالة غير صحيحة في القواعد المالية'
        end
        sides.each do |side, rules|
          unless %w[old new].include?(side) && rules.is_a?(Hash)
            raise ConfigurationError, 'طرف غير صحيح في القواعد المالية'
          end
          rules.each do |target, action|
            # Ignore untouched entries for fields subsequently removed.
            next if action.to_s.empty? || action == 'default'
            valid = %w[zero same].include?(action) || ids.any? { |id| action == "field:#{id}" }
            unless ids.include?(target.to_s) && valid
              raise ConfigurationError, "قاعدة مالية غير صالحة للحقل ##{target}"
            end
          end
        end
      end
      raw
    end

    # Each entry is TABLE:ISSUE_ID_COLUMN. Only explicitly configured tables are duplicated.
    def extra_links(settings = options)
      entries = settings.fetch('extra_issue_link_tables', '').to_s.split(/[\s,،;]+/).reject(&:empty?)
      entries.map do |entry|
        parts = entry.split(':', 2)
        unless parts.length == 2 && parts.all? { |v| v.match?(/\A[a-z][a-z0-9_]*\z/) }
          raise ConfigurationError, 'صيغة جداول الربط: table_name:issue_id_column'
        end
        if %w[issues custom_values attachments watchers journals time_entries issue_relations amanat_migration_runs].include?(parts.first)
          raise ConfigurationError, "جدول ممنوع: #{parts.first}"
        end
        parts
      end
    end
  end
end
