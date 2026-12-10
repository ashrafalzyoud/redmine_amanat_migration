# frozen_string_literal: true

module RedmineAmanatMigration
  # SQL-based writes are intentional: the migration does not call Issue#save,
  # so Redmine's normal Journal creation callback would otherwise be skipped.
  # All journal inserts occur in the SAME transaction as the changes they audit.
  module JournalWriter
    module_function

    def connection
      Issue.connection
    end

    def check_schema!
      %w[journals journal_details].each do |table|
        raise ConfigurationError, "جدول الجورنال #{table} غير موجود" unless connection.data_source_exists?(table)
      end
      { 'journals' => %w[id journalized_type journalized_id user_id notes created_on],
        'journal_details' => %w[id journal_id property prop_key old_value value] }.each do |table, names|
        missing = names - connection.columns(table).map(&:name)
        raise ConfigurationError, "جدول الجورنال #{table} ينقصه: #{missing.join(', ')}" if missing.any?
      end
    end

    def snapshot(id)
      issue = Issue.find(id)
      values = CustomValue.where(customized_type: 'Issue', customized_id: id).order(:id).pluck(:custom_field_id, :value)
      fields = values.group_by(&:first).transform_values { |parts| parts.map(&:last) }
      { 'status_id' => issue.status_id.to_s, 'parent_id' => issue.parent_id.to_s,
        'tracker_id' => issue.tracker_id.to_s, 'fields' => fields }
    end

    def write!(issue_id:, user:, notes:, before: nil)
      current = before ? snapshot(issue_id) : nil
      changes = []
      if before
        %w[status_id parent_id tracker_id].each do |key|
          old_value, new_value = before.fetch(key), current.fetch(key)
          changes << ['attr', key, old_value, new_value] if old_value != new_value
        end
        (before.fetch('fields').keys | current.fetch('fields').keys).sort.each do |field_id|
          old_values = before.fetch('fields').fetch(field_id, [])
          new_values = current.fetch('fields').fetch(field_id, [])
          next if old_values == new_values
          # Financial and numbering fields are scalar in this workflow.
          # Keep any multi-value changes readable without discarding them.
          old_value = old_values.join(', ')
          new_value = new_values.join(', ')
          changes << ['cf', field_id.to_s, old_value, new_value]
        end
      end
      id = insert!('journals', 'journalized_type' => 'Issue', 'journalized_id' => issue_id,
                                  'user_id' => user.id, 'notes' => notes,
                                  'created_on' => Time.current)
      changes.each do |property, key, previous, value|
        insert!('journal_details', 'journal_id' => id, 'property' => property,
                                   'prop_key' => key, 'old_value' => previous, 'value' => value)
      end
      id
    end

    def insert!(table, fields)
      quoted_columns = fields.keys.map { |name| connection.quote_column_name(name) }.join(', ')
      quoted_values = fields.values.map { |value| connection.quote(value) }.join(', ')
      id = connection.insert("INSERT INTO #{connection.quote_table_name(table)} (#{quoted_columns}) VALUES (#{quoted_values})", 'Amanat Journal', 'id')
      raise Error, "تعذر إنشاء الحركة في الجورنال #{table}" unless id.to_i.positive?
      id.to_i
    end
  end
end
