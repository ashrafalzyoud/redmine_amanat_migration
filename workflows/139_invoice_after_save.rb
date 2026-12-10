if self.is_a?(Invoice)
  

  # Fetch current and previous related_issue_ids
  new_related_issue_ids = Array(custom_field_value(663).to_s.split(',').map(&:to_i))
  old_related_issues = Issue.joins(:custom_values)
                             .where(custom_values: { custom_field_id: 621, customized_type: 'Issue' })
                             .where(tracker_id: [128, 161, 162])
                             .includes(:custom_values)
                             .to_a
                             .select do |issue|
                               issue.custom_field_value(621).to_s.gsub(/[\[\]"]/, '').split(',').map(&:strip).include?(id.to_s)
                             end

  old_related_issue_ids = old_related_issues.map(&:id)


  # Preload all related issues for processing
  related_issues = Issue.where(id: old_related_issue_ids + new_related_issue_ids).includes(:custom_values)

  ActiveRecord::Base.transaction do
    # Remove the invoice ID from old related issues
    (old_related_issue_ids - new_related_issue_ids).each do |issue_id|
      issue = related_issues.detect { |i| i.id == issue_id }
      next unless issue

      custom_field = issue.custom_field_values.detect { |cf| cf.custom_field_id == 621 }
      next unless custom_field

      current_values = Array(custom_field.value).flat_map { |value| value.to_s.gsub(/[\[\]"]/, '').split(',') }.map(&:strip)
      updated_values = current_values - [id.to_s]
      custom_field.value = updated_values

      unless issue.save
    
        raise ActiveRecord::Rollback, "خطأ أثناء تحديث المسألة ##{issue.id}"
      end
    end

    # Add the invoice ID to new related issues
    (new_related_issue_ids - old_related_issue_ids).each do |issue_id|
      issue = related_issues.detect { |i| i.id == issue_id }
      next unless issue

      custom_field = issue.custom_field_values.detect { |cf| cf.custom_field_id == 621 }
      next unless custom_field

      current_values = Array(custom_field.value).flat_map { |value| value.to_s.gsub(/[\[\]"]/, '').split(',') }.map(&:strip)
      updated_values = (current_values + [id.to_s]).uniq
      custom_field.value = updated_values

      unless issue.save
      
        raise ActiveRecord::Rollback, "خطأ أثناء تحديث المسألة ##{issue.id}"
      end
    end
  end
end
