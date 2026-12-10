# frozen_string_literal: true
# This profile is applied ONLY to the new work item. It never alters the old issue.
module RedmineAmanatMigration
  module ItemTransformation
    module_function

    # Budget Item Classification. Deployment-specific; configured through
    # FieldIds (default 539), never resolved by a guessed label lookup.

    FIELD_NAMES = {
      budget: ['تصنيف بند الموازنة'],
      decision: ['رقم القرار'],
      general: ['رقم البند العام'],
      sub: ['رقم البند الفرعي'],
      commitment: ['رقم الالتزام']
    }.freeze

    def resolve(issue, config, budget_line: nil, commitment_number: nil)
      # The new issue must retain the original subject byte-for-byte.
      # Ignore legacy `amanat_new_subject` saved in older plugin settings.
      subject = issue.subject.to_s
      raise ConfigurationError, 'اسم البند الأصلي فارغ؛ لا يمكن إنشاء نسخة مطابقة' if subject.empty?
      raise ConfigurationError, 'اسم البند الأصلي أطول من 255 حرفاً' if subject.length > 255

      # In this deployment "نوع بند العمل" is the built-in Redmine Tracker,
      # never a custom field. Ignore old persisted custom_field mode to ensure
      # upgrades from 0.9.3 do not fail or modify the wrong field.
      # For a selected position issue, its custom field #448 is the destination
      # Amanat tracker ID. BudgetLineCatalog has already checked that the
      # position is visible, same-project, tracker 184, and points to an allowed
      # Amanat tracker. Keep the old resolver for legacy callers without a line.
      tracker = if budget_line
                  selected_tracker_id = budget_line[:tracker_id].to_i
                  issue.project.trackers.find { |candidate| candidate.id == selected_tracker_id }
                else
                  Configuration.amanat_tracker_for(issue, config)
                end
      raise ConfigurationError, 'Tracker الأمانات المحدد في الحقل #448 غير مفعّل في المشروع' unless tracker
      target_tracker_id = tracker.id
      changes = {}

      budget_id = budget_field_id
      changes[budget_id] = target_value(budget_id, config['amanat_budget_value'], 'تصنيف بند الموازنة')

      forbidden = changes.keys & Planner::FIELDS.values
      raise ConfigurationError, "لا يجوز استخدام حقل مالي (#{forbidden.join(', ')}) مكان نوع البند أو تصنيف الموازنة" if forbidden.any?
      decision_id = field_id(config, 'amanat_decision_field_id', FIELD_NAMES[:decision], 'رقم القرار')
      general_id = field_id(config, 'amanat_general_field_id', FIELD_NAMES[:general], 'رقم البند العام')
      sub_id = field_id(config, 'amanat_sub_field_id', FIELD_NAMES[:sub], 'رقم البند الفرعي')
      commitment_id = field_id(config, 'amanat_commitment_field_id', FIELD_NAMES[:commitment], 'رقم الالتزام')
      [general_id, sub_id, commitment_id].each do |id|
        field = IssueCustomField.find_by(id: id)
        raise ConfigurationError, "حقل الترقيم ##{id} غير موجود" unless field
        if field.respond_to?(:multiple?) && field.multiple?
          raise ConfigurationError, "حقل الترقيم ##{id} متعدد القيم؛ يجب أن يكون حقلاً مفرداً"
        end
      end
      manual_fields = [
        decision_id, general_id, sub_id, commitment_id
      ]
      if manual_fields.uniq.size != 4 || (manual_fields & changes.keys).any? || (manual_fields & Planner::FIELDS.values).any?
        raise ConfigurationError, 'حقول رقم القرار والبند العام والفرعي ورقم الالتزام يجب أن تكون حقولاً مستقلة ولا تتداخل مع الحقول المالية أو التصنيف'
      end
      # Avoid creating an issue whose required fields cannot be shown/edited.
      if tracker.respond_to?(:custom_fields) && issue.project.respond_to?(:all_issue_custom_fields)
        available_ids = (tracker.custom_fields.to_a & issue.project.all_issue_custom_fields.to_a).map(&:id)
        required = [general_id, sub_id, commitment_id]
        missing = required - available_ids
        unless missing.empty?
          raise ConfigurationError, "حقول الترقيم المطلوبة #{missing.join(', ')} غير مفعّلة على Tracker الأمانات ومشروع السنة؛ فعّلها قبل الترحيل"
        end
      end

      numbering_values = {}
      derived_values = {}
      if budget_line
        general_value = budget_line[:general_value].to_s.strip
        sub_value = budget_line[:sub_value].to_s.strip
        commitment_value = commitment_number.to_s.strip
        raise ConfigurationError, 'اختر بند أمانات يحتوي رقم البند العام والفرعي' if general_value.empty? || sub_value.empty?
        raise ConfigurationError, 'أدخل رقم الالتزام قبل تنفيذ الترحيل' if commitment_value.empty?

        commitment_field = IssueCustomField.find(commitment_id)
        unless %w[string text int float].include?(commitment_field.field_format.to_s)
          raise ConfigurationError, "حقل رقم الالتزام ##{commitment_id} لا يقبل رقماً يدوياً؛ اجعل نوعه نصاً أو رقماً من إدارة الحقول المخصصة"
        end
        if commitment_field.field_format.to_s == 'int' && !commitment_value.match?(/\A\d+\z/)
          raise ConfigurationError, 'رقم الالتزام يجب أن يكون عدداً صحيحاً لهذا الحقل'
        end
        if commitment_field.field_format.to_s == 'float' && !commitment_value.match?(/\A\d+(?:[.,]\d+)?\z/)
          raise ConfigurationError, 'رقم الالتزام يجب أن يكون رقماً لهذا الحقل'
        end

        budget_key_field_id = RedmineMyRules::Configuration.id(:fields, :tender_budget_key)
        budget_key_field = IssueCustomField.find_by(id: budget_key_field_id)
        raise ConfigurationError, "حقل مفتاح بند الموازنة ##{budget_key_field_id} غير موجود" unless budget_key_field
        if tracker.respond_to?(:custom_fields) && issue.project.respond_to?(:all_issue_custom_fields)
          available_ids = (tracker.custom_fields.to_a & issue.project.all_issue_custom_fields.to_a).map(&:id)
          unless available_ids.include?(budget_key_field_id)
            raise ConfigurationError, "حقل مفتاح بند الموازنة ##{budget_key_field_id} غير مفعّل على Tracker الأمانات ومشروع السنة؛ فعّله قبل الترحيل"
          end
        end
        general_option = CustomFieldEnumeration.find_by(id: general_value, custom_field_id: general_id)
        sub_option = CustomFieldEnumeration.find_by(id: sub_value, custom_field_id: sub_id)
        general_code = general_option&.name.to_s.strip
        sub_code = sub_option&.name.to_s.strip
        unless general_code.match?(/\A\d+\z/) && sub_code.match?(/\A\d+\z/)
          raise ConfigurationError, 'تعذر تكوين مفتاح البند #541 من رقمي البند العام والفرعي'
        end
        budget_key = "#{general_code.to_i}#{sub_code.to_i}".to_i
        raise ConfigurationError, 'قيمة مفتاح البند #541 الناتجة غير صالحة' unless budget_key.positive?

        numbering_values = { general_id => general_value, sub_id => sub_value,
                             commitment_id => commitment_value }
        changes.merge!(numbering_values)
        # #541 is computed by an external custom-field plugin during normal
        # edits. Migration skips workflow callbacks, so persist it explicitly
        # from the selected general/sub-number before the destination is saved.
        derived_values[budget_key_field_id] = budget_key.to_s
      end
      changes.merge!(derived_values)
      { subject: subject, tracker_id: target_tracker_id, custom_values: changes,
        numbering_values: numbering_values,
        decision_number: issue.custom_field_value(decision_id).to_s,
        manual_fields_to_clear: manual_fields,
        required_field_ids: [general_id, sub_id, commitment_id] }
    end

    # The target issue starts with the source's manual values cleared, then the
    # explicitly selected Amanat numbers/commitment are written back. Keep the
    # same precedence in the final persisted-value verification.
    def expected_custom_values(transformation)
      cleared = transformation.fetch(:manual_fields_to_clear).to_h { |field_id| [field_id, ''] }
      cleared.merge(transformation.fetch(:custom_values))
    end

    def budget_field_id
      id = FieldIds[:budget_class]
      field = IssueCustomField.find_by(id: id)
      unless field
        raise ConfigurationError, "حقل «تصنيف بند الموازنة» رقم #{id} غير موجود كحقل مخصص للـIssues. راجع تعريفه قبل أي ترحيل."
      end
      # Field ID was explicitly confirmed by the administrator. Do not reject
      # valid localized field labels or renamed fields on a non-essential name check.
      # A real listed choice is still mandatory (see target_value).
      id
    end

    def number(raw, title)
      text = raw.to_s.strip
      raise ConfigurationError, "#{title}: اختر رقم ID صحيحاً من إعدادات البلجن" unless text.match?(/\A[1-9]\d*\z/)
      text.to_i
    end

    def field_id(config, key, labels, human_label)
      raw = config.fetch(key, '').to_s.strip
      if !raw.empty?
        id = number(raw, human_label)
        raise ConfigurationError, "حقل #{human_label} (##{id}) غير موجود" unless IssueCustomField.exists?(id)
        return id
      end
      normalized_names = labels.map { |s| Configuration.normalize_status_name(s) }
      matches = IssueCustomField.all.select do |field|
        normalized_names.include?(Configuration.normalize_status_name(field.name))
      end
      if matches.size != 1
        raise ConfigurationError, "تعذّر تحديد حقل «#{human_label}» تلقائياً. اختَر ID الحقل مرة واحدة في إعدادات البلجن."
      end
      matches.first.id
    end

    # Return the exact [display_name, stored_value] pairs used by Redmine.
    # Redmine's "Key/value list" is field_format=enumeration: its values are
    # CustomFieldEnumeration IDs, NOT labels and NOT custom_field.possible_values.
    # The official possible_values_options API gives [name, id] for that format
    # and a list of strings for a plain List field.
    def budget_options(field)
      unless field.respond_to?(:possible_values_options)
        raise ConfigurationError, "حقل الموازنة (##{field.id}) لا يدعم قراءة خيارات Redmine"
      end
      raw_options = Array(field.possible_values_options)
      options = raw_options.filter_map do |entry|
        label, stored_value = entry.is_a?(Array) ? [entry[0], entry[1]] : [entry, entry]
        label = label.to_s.strip
        value = stored_value.to_s.strip
        next if label.empty? || value.empty?
        [label, value]
      end
      options.uniq
    end

    # Resolve old settings that used the visible Arabic name without silently
    # selecting a wrong ID. A new settings form stores only Redmine's real key.
    def matching_budget_option(options, raw_value)
      selected = raw_value.to_s.strip
      return nil if selected.empty?
      by_key = options.select { |(_label, stored)| stored == selected }
      return by_key.first if by_key.length == 1
      return nil if by_key.length > 1
      normalized = Configuration.normalize_status_name(selected)
      by_name = options.select do |(label, _stored)|
        Configuration.normalize_status_name(label) == normalized
      end
      by_name.one? ? by_name.first : nil
    end

    def target_value(field_id, raw_value, human_label)
      field = IssueCustomField.find(field_id)
      values = budget_options(field)
      if values.empty?
        raise ConfigurationError, "حقل #{human_label} (##{field_id}) لا يعرض خيارات فعالة في Redmine؛ لن يُدخل البلجن قيمة تخمينية. تأكد من خيارات الحقل."
      end

      configured = raw_value.to_s.strip
      if configured.empty?
        candidates = values.select do |(label, _key)|
          Configuration.normalize_status_name(label).start_with?('امانات')
        end
        unless candidates.one?
          raise ConfigurationError, "حدّد قيمة «أمانات» المطلوبة لحقل #{human_label} مرة واحدة من إعدادات البلجن (يوجد #{candidates.length} مطابقات تلقائية)."
        end
        return candidates.first[1]
      end

      option = matching_budget_option(values, configured)
      unless option
        raise ConfigurationError, "القيمة المحفوظة «#{configured}» ليست خياراً فعالاً وحيداً في حقل #{human_label} (##{field_id}). اختر القيمة الصحيحة من القائمة الموجودة في تكوين البلجن."
      end
      option[1]
    end

  end
end
