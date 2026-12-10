# frozen_string_literal: true

module RedmineAmanatMigration
  # Single source of truth for every site-specific custom-field ID.
  # Defaults equal the IDs confirmed on the original installation, so existing
  # installs behave exactly as before. The six financial field IDs come from
  # the unified My Rules tender settings; migration-only fields use field_id_*.
  module FieldIds
    DEFAULTS = {
      budget: 68, award: 294, paid: 292, unpaid: 293, raised: 239,
      budget_class: 539, number_general: 536, number_sub: 537,
      number_commitment: 418, savings: 295
    }.freeze
    FINANCIAL = %i[budget award paid unpaid raised].freeze
    FINANCIAL_SETTING_KEYS = {
      budget: 'tender_observed_field_id', award: 'tender_referral_field_id',
      paid: 'tender_paid_field_id', unpaid: 'tender_unpaid_field_id',
      raised: 'tender_submitted_field_id', savings: 'tender_savings_field_id'
    }.freeze
    ACTIVE_SETTING_KEYS = ((DEFAULTS.keys - FINANCIAL - [:savings]).map { |name| "field_id_#{name}" } +
                          FINANCIAL_SETTING_KEYS.values).freeze
    NUMBERS = %i[number_general number_sub number_commitment].freeze
    SETTING_KEYS = DEFAULTS.keys.to_h { |name| [name, "field_id_#{name}"] }.freeze

    module_function

    def raw_settings
      return {} unless defined?(::Setting) && ::Setting.respond_to?(:plugin_redmine_amanat_migration)
      ::Setting.plugin_redmine_amanat_migration || {}
    end

    # Resolved hash {name => Integer}; memoized by the raw override values, so
    # a settings change is picked up immediately and the hot path allocates
    # nothing but one small array.
    def all(settings = raw_settings)
      key = (SETTING_KEYS.values + FINANCIAL_SETTING_KEYS.values).uniq.map { |k| settings[k].to_s.strip }
      @memo = nil unless @memo_key == key
      @memo_key = key
      @memo ||= DEFAULTS.to_h do |name, default|
        unified_key = FINANCIAL_SETTING_KEYS[name]
        unified_value = unified_key && settings[unified_key].to_s.strip
        legacy_value = settings[SETTING_KEYS.fetch(name)].to_s.strip unless unified_key
        text = unified_key ? (unified_value unless unified_value.empty?) : legacy_value
        text = default.to_s if text.to_s.empty?
        [name, text.match?(/\A[1-9]\d*\z/) ? text.to_i : default]
      end.freeze
    end

    def [](name) = all.fetch(name)
    def financial = all.slice(*FINANCIAL)
    def financial_ids = financial.values
    def numbers = all.values_at(*NUMBERS)

    def migrate_legacy_financial_settings_safely!
      return false unless Setting.table_exists?

      settings = (Setting.plugin_redmine_amanat_migration || {}).deep_dup
      changed = false
      FINANCIAL_SETTING_KEYS.each do |name, unified_key|
        next unless settings[unified_key].to_s.strip.empty?

        legacy_value = settings[SETTING_KEYS.fetch(name)].to_s.strip
        next unless legacy_value.match?(/\A[1-9]\d*\z/)

        settings[unified_key] = legacy_value
        changed = true
      end
      if changed
        Setting.plugin_redmine_amanat_migration = settings
        Rails.logger.info('[redmine_amanat_migration][settings] migrated_legacy_financial_field_ids_to_tender_settings')
      end
      true
    rescue StandardError => e
      Rails.logger.warn("[redmine_amanat_migration][settings] financial_field_settings_migration_skipped class=#{e.class} message=#{e.message.inspect}")
      false
    end

    # One query, no guessing: every configured ID must be a distinct, existing
    # Issue custom field. Called once per migration preparation.
    def validate!(settings = raw_settings)
      invalid = ACTIVE_SETTING_KEYS.select do |setting|
        value = settings[setting].to_s.strip
        !value.empty? && !value.match?(/\A[1-9]\d*\z/)
      end
      raise ConfigurationError, "أرقام حقول غير صالحة: #{invalid.join(', ')}" if invalid.any?
      ids = all(settings)
      dupes = ids.values.group_by(&:itself).select { |_id, list| list.size > 1 }.keys
      raise ConfigurationError, "أرقام الحقول مكررة في الإعدادات: #{dupes.join(', ')}" if dupes.any?
      found = IssueCustomField.where(id: ids.values).pluck(:id)
      missing = ids.select { |_name, id| !found.include?(id) }
      return true if missing.empty?
      raise ConfigurationError, 'حقول مخصصة غير موجودة: ' + missing.map { |name, id| "#{name}=##{id}" }.join(', ')
    end
  end
end
