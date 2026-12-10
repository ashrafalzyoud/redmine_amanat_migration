# frozen_string_literal: true

module RedmineMyRules
  module Configuration
    ROOT = File.expand_path('../..', __dir__)
    IDS = YAML.load_file(File.join(ROOT, 'config', 'ids.yml')).freeze
    TENDER_DEFAULTS = {
      'tender_item_tracker_ids' => [121, 122, 123, 124, 232, 233, 234, 235],
      'tender_settlement_tracker_ids' => [241, 239, 223, 214, 209, 210, 211, 197, 196, 195, 194, 193, 189, 190, 191, 192, 1, 4, 5, 167, 6, 7, 2, 3, 8, 132, 9, 14, 18, 133, 10, 11, 12, 13, 131, 17, 19, 16, 20, 25, 28, 29, 30, 31, 32, 33, 34, 23, 35, 36, 37, 38, 39, 40, 95, 114, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 57, 58, 73, 119, 188, 137, 74, 61, 62, 63, 64, 65, 66, 175, 176, 177, 98, 113, 178, 179, 97, 99, 100, 101, 96, 135, 173, 174, 170, 185, 67, 68, 117, 70, 71, 72, 118, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 169, 168, 130, 88, 89, 90, 91, 92, 93, 94, 138, 116, 102, 104, 105, 106, 107, 108, 109, 110, 134, 111, 112, 120, 21, 56, 24, 22, 27, 136, 26, 59, 60, 115, 69, 186, 172, 171, 139, 201, 202, 203, 204, 205, 206, 207, 222, 242],
      'tender_trust_tracker_ids' => [200, 201, 202, 203, 204, 205, 206, 207, 222, 213],
      'tender_company_tracker_id' => 126,
      'tender_payment_tracker_id' => 128,
      'tender_observed_field_id' => 68,
      'tender_referral_field_id' => 294,
      'tender_paid_field_id' => 292,
      'tender_unpaid_field_id' => 293,
      'tender_submitted_field_id' => 239,
      'tender_savings_field_id' => 295
    }.freeze

    LEGACY_SETTING_KEYS = (TENDER_DEFAULTS.keys + ['skip_unchanged_rollups']).freeze

    module_function

    def id(category, name)
      IDS.fetch(category.to_s).fetch(name.to_s)
    end

    # Redmine keeps one cached Setting value per process and replaces that
    # object when settings change (also across processes, on the next request).
    # Keying our memo on that object's identity therefore needs no manual
    # invalidation and never serves stale values.
    def memo
      primary = Setting.plugin_redmine_amanat_migration
      legacy = if Setting.available_settings.key?('plugin_redmine_my_rules')
                 Setting.plugin_redmine_my_rules
               end
      unless @memo_primary.equal?(primary) && @memo_legacy.equal?(legacy)
        @memo_primary = primary
        @memo_legacy = legacy
        # The unified plugin's settings win. Legacy My Rules values provide a
        # fallback until they have been copied into the unified settings row.
        @memo_source = normalized_settings(legacy).merge(normalized_settings(primary))
        @memo = {}
      end
      @memo
    end

    def normalized_settings(source)
      (source || {}).each_with_object({}) do |(key, value), result|
        result[key.to_s] = value
      end
    end

    def setting(name)
      memo
      source = @memo_source || {}
      source[name.to_s] || source[name.to_sym]
    end

    def migrate_legacy_settings_safely!
      return false unless Setting.table_exists?

      RedmineMyRules::ProjectRuleSettings.register_legacy_plugin_setting!
      legacy = Setting.plugin_redmine_my_rules || {}
      current = (Setting.plugin_redmine_amanat_migration || {}).deep_dup
      changed = false
      LEGACY_SETTING_KEYS.each do |key|
        next if current.key?(key) || current.key?(key.to_sym)

        legacy_key = legacy.key?(key) ? key : key.to_sym
        next unless legacy.key?(legacy_key)

        current[key] = legacy[legacy_key]
        changed = true
      end
      Setting.plugin_redmine_amanat_migration = current if changed
      Rails.logger.info("[redmine_amanat_migration][settings] migrated_legacy_my_rules_keys=#{LEGACY_SETTING_KEYS.inspect}") if changed
      true
    rescue StandardError => e
      Rails.logger.warn("[redmine_amanat_migration][settings] legacy_my_rules_settings_migration_skipped class=#{e.class} message=#{e.message.inspect}")
      false
    end

    def tender_tracker_ids(role)
      key = "tender_#{role}_tracker_ids"
      memo[key] ||= Array(setting(key) || TENDER_DEFAULTS.fetch(key)).map(&:to_i).reject(&:zero?).freeze
    end

    def tender_tracker_id(role)
      key = "tender_#{role}_tracker_id"
      memo[key] ||= (setting(key) || TENDER_DEFAULTS.fetch(key)).to_i
    end

    def tender_field_id(role)
      key = "tender_#{role}_field_id"
      memo[key] ||= (setting(key) || TENDER_DEFAULTS.fetch(key)).to_i
    end

    # Default ON. Stored by the settings form as '1' / '0'.
    def skip_unchanged_rollups?
      value = setting('skip_unchanged_rollups')
      value.nil? || !%w[0 false].include?(value.to_s)
    end
  end
end
