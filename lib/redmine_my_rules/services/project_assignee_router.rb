# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Assigns a group from project custom field 602 for the status set that
    # explicitly uses project-level responsible-department routing.
    class ProjectAssigneeRouter
      # True only when project field 602 holds a value. A blank field means the
      # project was not configured yet, so callers fall back to the legacy
      # assignee-list validation instead of blocking the save.
      def self.project_group_configured?(project)
        field_id = Configuration.id(:fields, :responsible_department_group_project)
        !project.custom_field_value(field_id).to_s.strip.empty?
      rescue StandardError
        false
      end

      # For tender projects, project custom field 602 stores the Group ID that
      # receives issues when they enter the responsible-department statuses.
      def self.assign_from_project_group_id(issue)
        project = issue.project
        unless project
          issue.errors.add(:base, 'لا يمكن تحديد المحال إليه لأن البند غير مرتبط بمشروع.')
          log(:error, "project_missing issue_id=#{issue.id.inspect}")
          return false
        end

        field_id = Configuration.id(:fields, :responsible_department_group_project)
        field = ProjectCustomField.find_by(id: field_id)
        unless field
          issue.errors.add(:base, "لم يتم العثور على حقل المشروع رقم #{field_id} لرقم مجموعة المحال إليه.")
          log(:error, "group_id_project_field_missing issue_id=#{issue.id.inspect} project_id=#{project.id} field_id=#{field_id}")
          return false
        end

        unless field.field_format.to_s == 'int'
          issue.errors.add(:base, "حقل المشروع رقم #{field_id} يجب أن يكون من النوع Integer.")
          log(:error, "group_id_project_field_wrong_type issue_id=#{issue.id.inspect} project_id=#{project.id} field_id=#{field_id} field_format=#{field.field_format.inspect}")
          return false
        end

        raw_group_id = project.custom_field_value(field_id).to_s.strip
        unless raw_group_id.match?(/\A[1-9]\d*\z/)
          issue.errors.add(:base, "أدخل Group ID صحيحاً في حقل المشروع رقم #{field_id} ليتم تحويل البند إلى الإدارة المعنية.")
          log(:error, "group_id_project_field_empty_or_invalid issue_id=#{issue.id.inspect} project_id=#{project.id} field_id=#{field_id} value=#{raw_group_id.inspect}")
          return false
        end

        group = Principal.active.find_by(id: raw_group_id.to_i)
        unless group.is_a?(Group)
          issue.errors.add(:base, "المجموعة رقم #{raw_group_id} المحددة في حقل المشروع #{field_id} غير موجودة أو غير فعالة.")
          log(:error, "group_id_not_active issue_id=#{issue.id.inspect} project_id=#{project.id} field_id=#{field_id} group_id=#{raw_group_id} principal_type=#{group&.type.inspect}")
          return false
        end

        unless issue.assignable_users.include?(group)
          issue.errors.add(:base, "المجموعة رقم #{group.id} موجودة، لكنها غير قابلة للإسناد في هذا المشروع. تأكد من تفعيل إسناد البنود إلى المجموعات وإضافة المجموعة للمشروع بدور يسمح بالإسناد.")
          log(:error, "group_not_assignable issue_id=#{issue.id.inspect} project_id=#{project.id} field_id=#{field_id} group_id=#{group.id} group_assignment_enabled=#{Setting.issue_group_assignment?}")
          return false
        end

        issue.assigned_to = group
        log(:debug, "assigned_from_project_field issue_id=#{issue.id.inspect} project_id=#{project.id} status_id=#{issue.status_id} field_id=#{field_id} group_id=#{group.id}")
        true
      rescue StandardError => e
        issue.errors.add(:base, 'تعذر تعيين مجموعة المحال إليه من حقل المشروع رقم 602. راجع سجل Redmine.')
        log(:error, "project_group_assignment_exception issue_id=#{issue&.id.inspect} project_id=#{issue&.project_id.inspect} class=#{e.class} message=#{e.message.inspect} backtrace=#{Array(e.backtrace).first(8).join(' | ')}")
        false
      end

      def self.log(level, message)
        Rails.logger.public_send(level, "[redmine_my_rules][assignee_router] #{message}")
      end
      private_class_method :log
    end
  end
end
