# frozen_string_literal: true

module RedmineAmanatMigration
  # The budget-line source is an administration financial-position issue
  # (tracker 184), not an Amanat work-item issue. Its custom field #448 stores
  # the destination Amanat tracker ID; fields #536/#537 store the general and
  # sub-number. Multiple position issues for one tracker are separate choices.
  module BudgetLineCatalog
    module_function

    def entries(issue, user: User.current, target_tracker_id: nil)
      selected_tracker_id = target_tracker_id.to_s
      config = source_config(issue)
      return [] if config[:destination_trackers].empty?

      fields = numbering_fields!
      field_ids = [config[:tracker_type_field_id], config[:general_field_id], config[:sub_field_id]]
      position_issues = Issue.visible(user).where(project_id: issue.project_id,
                                                  tracker_id: config[:position_tracker_id])
      rows = position_issues.order(:subject, :id).distinct.pluck(:id, :subject)
      return [] if rows.empty?

      values_by_issue = CustomValue.where(customized_type: 'Issue',
                                          customized_id: position_issues.reorder(nil).reselect(:id),
                                          custom_field_id: field_ids)
                                   .order(:id).pluck(:customized_id, :custom_field_id, :value)
                                   .group_by { |issue_id, _field_id, _value| issue_id.to_i }

      rows.filter_map do |position_id, subject|
        next if position_id.to_i == issue.id.to_i

        grouped = values_by_issue.fetch(position_id.to_i, []).group_by { |_id, field_id, _value| field_id.to_i }
        target_tracker_id = one_tracker_value(grouped.fetch(config[:tracker_type_field_id], []).map(&:last))
        tracker = config[:destination_trackers][target_tracker_id]
        next unless tracker
        next if selected_tracker_id.present? && tracker.id.to_s != selected_tracker_id

        general_value = one_value(grouped.fetch(config[:general_field_id], []).map(&:last))
        sub_value = one_value(grouped.fetch(config[:sub_field_id], []).map(&:last))
        next unless general_value && sub_value

        {
          id: position_id.to_i,
          tracker_id: target_tracker_id,
          tracker_name: tracker.name.to_s,
          subject: subject.to_s,
          general_value: general_value,
          sub_value: sub_value,
          general_label: display_value(fields[config[:general_field_id]], general_value),
          sub_label: display_value(fields[config[:sub_field_id]], sub_value)
        }
      end.sort_by do |entry|
        [number_label_sort_key(entry[:general_label]), number_label_sort_key(entry[:sub_label]), entry[:id]]
      end
    end

    # Re-read the selected position issue and all three source fields during
    # preview/execution. It must still be visible, same-project, tracker 184,
    # and point to an allowed, project-enabled Amanat tracker in field #448.
    def find(issue, position_issue_id, user: User.current, lock: false)
      id = Integer(position_issue_id.to_s, 10, exception: false)
      return nil unless id&.positive?

      config = source_config(issue)
      return nil if config[:destination_trackers].empty?

      relation = Issue.visible(user).where(id: id, project_id: issue.project_id,
                                           tracker_id: config[:position_tracker_id])
      relation = relation.lock(true) if lock
      row = relation.pluck(:id, :subject).first
      return nil unless row && row.first.to_i != issue.id.to_i

      fields = numbering_fields!
      field_ids = [config[:tracker_type_field_id], config[:general_field_id], config[:sub_field_id]]
      values_relation = CustomValue.where(customized_type: 'Issue', customized_id: id,
                                          custom_field_id: field_ids)
      values_relation = values_relation.lock(true) if lock
      grouped = values_relation.order(:id).pluck(:custom_field_id, :value)
                             .group_by { |field_id, _value| field_id.to_i }
      target_tracker_id = one_tracker_value(grouped.fetch(config[:tracker_type_field_id], []).map(&:last))
      tracker = config[:destination_trackers][target_tracker_id]
      return nil unless tracker

      general_value = one_value(grouped.fetch(config[:general_field_id], []).map(&:last))
      sub_value = one_value(grouped.fetch(config[:sub_field_id], []).map(&:last))
      return nil unless general_value && sub_value

      {
        id: row[0].to_i,
        tracker_id: target_tracker_id,
        tracker_name: tracker.name.to_s,
        subject: row[1].to_s,
        general_value: general_value,
        sub_value: sub_value,
        general_label: display_value(fields[config[:general_field_id]], general_value),
        sub_label: display_value(fields[config[:sub_field_id]], sub_value)
      }
    end

    def display_value(field, stored_value)
      return stored_value unless field&.respond_to?(:possible_values_options)

      match = Array(field.possible_values_options).find do |entry|
        value = entry.is_a?(Array) ? entry[1] : entry
        value.to_s == stored_value.to_s
      end
      match ? (match.is_a?(Array) ? match[0].to_s : match.to_s) : stored_value
    end

    def number_label_sort_key(value)
      text = value.to_s.strip.delete(',')
      numeric = Float(text, exception: false)
      numeric.nil? ? [1, text] : [0, numeric]
    end

    def source_config(issue)
      unless defined?(RedmineMyRules::Configuration)
        raise ConfigurationError, 'إعدادات My Rules الموحدة غير محمّلة؛ لا يمكن تحديد موقف مالي الإدارة.'
      end

      position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
      tracker_type_field_id = RedmineMyRules::Configuration.id(:fields, :tender_tracker_type)
      general_field_id, sub_field_id, = FieldIds.numbers
      tracker_type_field = IssueCustomField.find_by(id: tracker_type_field_id)
      unless tracker_type_field
        raise ConfigurationError, "حقل نوع بند العمل ##{tracker_type_field_id} غير موجود"
      end
      if tracker_type_field.multiple?
        raise ConfigurationError, "حقل نوع بند العمل ##{tracker_type_field_id} يجب أن يكون أحادي القيمة"
      end
      allowed_tracker_ids = RedmineMyRules::Configuration.tender_tracker_ids(:trust)
      destination_trackers = Configuration.amanat_tracker_candidates(issue).index_by(&:id)

      {
        position_tracker_id: position_tracker_id,
        tracker_type_field_id: tracker_type_field_id,
        general_field_id: general_field_id,
        sub_field_id: sub_field_id,
        allowed_tracker_ids: allowed_tracker_ids,
        destination_trackers: destination_trackers.select { |id, _tracker| allowed_tracker_ids.include?(id) }
      }
    end

    def numbering_fields!
      general_id, sub_id, = FieldIds.numbers
      field_ids = [general_id, sub_id]
      found_fields = IssueCustomField.where(id: field_ids).index_by(&:id)
      missing = field_ids - found_fields.keys
      raise ConfigurationError, "حقول رقم البند العام/الفرعي غير موجودة: #{missing.join(', ')}" if missing.any?

      fields = field_ids.each_with_object({}) { |id, result| result[id] = found_fields.fetch(id) }
      multiple = fields.values.select(&:multiple?)
      if multiple.any?
        raise ConfigurationError, "حقول أرقام البنود يجب أن تكون أحادية القيمة: #{multiple.map(&:id).join(', ')}"
      end
      fields
    end

    def one_tracker_value(values)
      values = values.map { |value| value.to_s.strip }.reject(&:empty?)
      return nil unless values.one? && values.first.match?(/\A[1-9]\d*\z/)

      values.first.to_i
    end

    def one_value(values)
      values = values.map { |value| value.to_s.strip }.reject(&:empty?)
      values.one? ? values.first : nil
    end
    private_class_method :source_config, :numbering_fields!, :one_tracker_value, :one_value, :display_value,
                         :number_label_sort_key
  end
end
