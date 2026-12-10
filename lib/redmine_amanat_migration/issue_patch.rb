# frozen_string_literal: true
require 'json'
require_relative 'field_ids'
require_relative 'run_index'

module RedmineAmanatMigration
  # Validation only. Applies to issue IDs created by this plugin; every other
  # issue returns on the first guard without any database access.
  # (Number propagation lives in IssuesControllerPatch.)
  module IssuePatch
    DESCENDANT_NUMBER_SCENARIOS = %w[companies_only open_only closed_only mixed].freeze

    def validate_amanat_required_numbers
      metadata = amanat_migration_metadata
      return unless metadata
      required = metadata.fetch('numbering_field_ids') do
        DESCENDANT_NUMBER_SCENARIOS.include?(metadata['scenario_key']) ? FieldIds.numbers : metadata['required_field_ids']
      end
      return unless required.is_a?(Array) && required.length == 3
      ['رقم البند العام', 'رقم البند الفرعي', 'رقم الالتزام'].each_with_index do |label, index|
        field_id = required[index].to_i
        value = field_id.positive? ? custom_field_value(field_id) : nil
        if Array(value).all? { |v| v.to_s.strip.empty? }
          errors.add(:base, "#{label} مطلوب قبل حفظ بند الأمانات الجديد")
        end
      end
    end

    private

    def amanat_migration_metadata
      return @amanat_migration_metadata if defined?(@amanat_migration_metadata)
      @amanat_migration_metadata = nil
      return nil unless RunIndex.migrated?(self)
      db = self.class.connection
      row = db.select_one("SELECT scenario, report_json FROM #{db.quote_table_name(RunIndex::TABLE)} " \
                          "WHERE new_issue_id=#{db.quote(id)} LIMIT 1")
      return nil unless row
      data = JSON.parse(row.fetch('report_json'))
      @amanat_migration_metadata = data.merge('scenario_key' => row.fetch('scenario'))
    end
  end
end
