# frozen_string_literal: true

module RedmineAmanatMigration
  # Presentation only. Never rewrites Redmine's custom-field definitions or
  # financial migration rules. Reads display/value pairs from Redmine's
  # CustomField database-backed possible_values_options API.
  module NumberingForm
    module_function

    TEXT_FORMATS = %w[string text int float].freeze

    def migrated_new_item?(issue)
      RunIndex.migrated?(issue)
    end

    def text_compatible?(field)
      field && TEXT_FORMATS.include?(field.field_format.to_s)
    end

    def choices(field, issue: nil)
      return [] unless field && field.respond_to?(:possible_values_options)
      options = Array(field.possible_values_options).filter_map do |entry|
        label, key = entry.is_a?(Array) ? entry[0, 2] : [entry, entry]
        label, key = label.to_s.strip, key.to_s.strip
        [label, key] unless label.empty? || key.empty?
      end.uniq
      return options if options.any? || issue.nil? || !text_compatible?(field)

      # Text fields sometimes have no configured choices despite saved values.
      # Use only numbers from VISIBLE issues in this project's DB, never values
      # from unrelated projects or permission-restricted records.
      visible = Issue.visible(User.current).where(project_id: issue.project_id).select(:id)
      saved = CustomValue.where(customized_type: 'Issue', customized_id: visible,
                                custom_field_id: field.id).where.not(value: [nil, ''])
                         .distinct.order(:value).limit(250).pluck(:value)
      saved.map { |value| [value.to_s, value.to_s] }
    end

    def edit_payload(issue)
      return nil unless migrated_new_item?(issue)
      general_id, sub_id, commitment_id = RunIndex.numbering_fields(issue.id)
      present = CustomValue.where(customized_type: 'Issue', customized_id: issue.id,
                                  custom_field_id: [general_id, sub_id, commitment_id])
                           .pluck(:custom_field_id, :value).group_by { |field_id, _value| field_id.to_i }
      complete = [general_id, sub_id, commitment_id].all? do |field_id|
        values = present.fetch(field_id, []).map(&:last)
        values.one? && values.first.to_s.strip.present?
      end
      return nil if complete

      fields = IssueCustomField.where(id: [general_id, sub_id, commitment_id]).index_by(&:id)
      {
        ids: { general: general_id, sub: sub_id, commitment: commitment_id },
        general: choices(fields[general_id], issue: issue),
        sub: choices(fields[sub_id], issue: issue),
        commitment_text: text_compatible?(fields[commitment_id]),
        commitment_format: fields[commitment_id]&.field_format.to_s
      }
    end
  end
end
