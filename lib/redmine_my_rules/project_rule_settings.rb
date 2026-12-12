# frozen_string_literal: true

module RedmineMyRules
  class ProjectRuleSettings
    DATA_SETTING_NAME = 'plugin_redmine_my_rules_data'.freeze
    UNIFIED_ASSIGNMENT_KEY = '018_85c4d3e2'.freeze
    PROCUREMENT_ASSIGNMENT_KEY = '018_procurement_assignment'.freeze
    ASSIGNMENT_KEYS = [UNIFIED_ASSIGNMENT_KEY, PROCUREMENT_ASSIGNMENT_KEY].freeze
    LEGACY_WATCHER_KEY = '015_0e7f3c5c'.freeze
    LEGACY_AUTO_WATCHER_KEY = '048_9ed78940'.freeze
    DEFAULT_WORKFLOW_KEYS = %w[
      001_25dcbc16
      002_11aaf323
      002_802d8a24
      003_e93ba961
      004_60e0ebdc
      007_f94dca7e
      008_eaa55223
      014_a349c458
      017_3d39a345
      018_85c4d3e2
      018_procurement_assignment
      022_c7f85b14
      030_64a240e2
      031_ff213621
      032_ae3b9335
      034_25c35b3e
      038_ce9e7150
      039_c79f35f3
      042_040ffd59
      043_a90a0563
      044_ee31fe5f
      044_procurement_cancellation
      141_a81b92e1
      144_1ddb1e65
      148_7e688ea8
    ].freeze
    LEGACY_DATA_KEYS = %w[
      project_rules
      responsible_admin_field_ids
      responsible_admin_user_ids
      responsible_admin_mappings
      source_projects_seeded_v1
      source_projects_seeded_v2
      source_projects_seeded_v3
    ].freeze
    class << self
      # Keep the former plugin setting readable during consolidation. It is
      # intentionally not registered as a Redmine plugin or shown in the UI.
      def register_legacy_plugin_setting!
        return if Setting.available_settings.key?('plugin_redmine_my_rules')

        Setting.define_setting('plugin_redmine_my_rules', { 'default' => {}, 'serialized' => true })
      end

      def register_data_setting!
        return if Setting.available_settings.key?(DATA_SETTING_NAME)

        Setting.define_setting(DATA_SETTING_NAME, { 'default' => {}, 'serialized' => true })
      end

      # Move project selections and mappings out of plugin configuration. Redmine
      # replaces plugin configuration with exactly the submitted settings hash.
      def migrate_legacy_data!
        return unless Setting.table_exists?

        register_legacy_plugin_setting!
        register_data_setting!
        stored_data = Setting.public_send(DATA_SETTING_NAME) || {}
        legacy_settings = (Setting.plugin_redmine_my_rules || {}).deep_dup
        migrated_data = stored_data.deep_dup
        changed_data = false

        LEGACY_DATA_KEYS.each do |key|
          next if migrated_data.key?(key) || migrated_data.key?(key.to_sym)

          legacy_key = legacy_settings.key?(key) ? key : key.to_sym
          next unless legacy_settings.key?(legacy_key)

          migrated_data[key] = legacy_settings[legacy_key]
          changed_data = true
        end

        Setting.public_send("#{DATA_SETTING_NAME}=", migrated_data) if changed_data

        cleaned_settings = legacy_settings.each_with_object({}) do |(key, value), result|
          result[key] = value unless LEGACY_DATA_KEYS.include?(key.to_s)
        end
        if cleaned_settings.size != legacy_settings.size
          Setting.plugin_redmine_my_rules = cleaned_settings
        end

        if changed_data
          Rails.logger.info("[redmine_my_rules][settings] migrated_legacy_project_data keys=#{(migrated_data.keys & LEGACY_DATA_KEYS).inspect}")
        end
        @legacy_data_migration_checked = true
        migrated_data
      end

      # A missing database/settings table must not prevent rake tasks or the
      # Redmine process from starting. Migration can be retried by data access
      # after the database is available.
      def migrate_legacy_data_safely!
        unless Setting.table_exists?
          Rails.logger.warn('[redmine_my_rules][settings] legacy_migration_skipped reason=settings_table_missing')
          return false
        end

        migrate_legacy_data!
        true
      rescue StandardError => e
        Rails.logger.warn("[redmine_my_rules][settings] legacy_migration_skipped class=#{e.class} message=#{e.message.inspect}")
        false
      end

      def data
        register_data_setting!
        migrate_legacy_data! unless @legacy_data_migration_checked
        Setting.public_send(DATA_SETTING_NAME) || {}
      end

      def replace_data(value)
        register_data_setting!
        Setting.public_send("#{DATA_SETTING_NAME}=", value || {})
      end

      # Memoized on the identity of Redmine's cached setting value, which is
      # replaced whenever the data changes (see Configuration.memo).
      def selected_keys(project_id)
        settings = data
        unless @keys_source.equal?(settings)
          @keys_source = settings
          @keys_cache = {}
        end
        @keys_cache[project_id.to_i] ||= begin
          projects = settings['project_rules'] || settings[:project_rules] || {}
          project_key = project_id.to_s
          has_project_selection = projects.key?(project_key) || projects.key?(project_id.to_i)
          selected = if has_project_selection
                       projects[project_key] || projects[project_id.to_i]
                     else
                       DEFAULT_WORKFLOW_KEYS
                     end
          normalize_keys(selected).freeze
        end
      end

      def normalize_keys(keys)
        Array(keys).map do |value|
          key = value.to_s
          [LEGACY_WATCHER_KEY, LEGACY_AUTO_WATCHER_KEY].include?(key) ? UNIFIED_ASSIGNMENT_KEY : key
        end.uniq
      end

      def enabled?(project_id, workflow_key)
        selected_keys(project_id).include?(workflow_key.to_s)
      end

      def explicit_selection?(project_id)
        settings = data
        projects = settings['project_rules'] || settings[:project_rules] || {}
        projects.key?(project_id.to_s) || projects.key?(project_id.to_i)
      end

      def save(project_id, workflow_keys, user_id: nil, note: nil)
        settings = data.deep_dup
        settings['project_rules'] ||= {}
        keys = normalize_keys(workflow_keys)
        if settings['project_rules'][project_id.to_s] != keys
          Services::RuleSettingsTransfer.record_history(settings, project_id, keys, user_id: user_id, note: note)
        end
        settings['project_rules'][project_id.to_s] = keys
        replace_data(settings)
      end

      # Global execution-order overrides and per-rule field triggers.
      def rule_order
        (data['rule_order'] || data[:rule_order] || {})
      end

      def rule_options
        (data['rule_options'] || data[:rule_options] || {})
      end

    end
  end
end
