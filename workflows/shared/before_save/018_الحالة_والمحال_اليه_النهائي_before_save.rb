# frozen_string_literal: true

# Department routing for the statuses covered by this shared workflow.
routing_field_id = 12
secondary_field_id = 10
manual_statuses = [239, 1, 3, 29, 30, 40, 42, 49, 52, 53, 66, 78, 79, 80]
allowed_assignees = [
  241, 223, 239, 240, 222, 209, 210, 211, 197, 196, 195, 194,
  193, 189, 190, 191, 192, *(6..34),
  46, 48, 49, 51, 53, 54, 55, 71, 149, 305, 242, 281, 282
]
assignee_by_field = { '25' => 59, '26' => 60, '24' => 58, '23' => 57, '539' => 236 }
assignee_by_secondary_field = { '18' => 70, '19' => 69 }
assignee_by_status = {
  6 => 70, 55 => 69, 2 => 56, 32 => 61, 44 => 62, 36 => 63, 45 => 72,
  46 => 65, 47 => 64, 37 => 66, 38 => 67, 39 => 68, 69 => 241
}
statuses_routed_by_field = [4, 5, 56, 54, 43, 26, 31, 18, 19, 20, 21, 22]

actor = User.current
if !new_record? && !actor&.admin? && !RedmineMyRules::WorkflowRunner.automatic_issue_update?(self)
  # Authorize against the saved assignment, before any routing or manual change.
  saved_assignee_id = attribute_in_database('assigned_to_id')
  can_view_all = actor&.logged? && actor.roles_for_project(project).any? do |role|
    role.issues_visibility == 'all' && role.permissions_tracker?(:view_issues, tracker)
  end
  assigned_to_actor = actor&.logged? && saved_assignee_id &&
    (saved_assignee_id == actor.id || actor.group_ids.include?(saved_assignee_id))
  unless can_view_all || assigned_to_actor
    errors.add(:base, 'التعديل مسموح فقط للمحال إليه الحالي أو لأعضاء الإدارة المحال إليها البند.')
    return
  end
end

# In the manual statuses the assignee is the value of the project integer field 602 (Group ID).
if manual_statuses.include?(status_id)
  assignee_from_field = project&.custom_field_value(602).to_s.strip
  if assignee_from_field.match?(/\A\d+\z/) && assignee_from_field.to_i.positive?
    self.assigned_to_id = assignee_from_field.to_i
  elsif !allowed_assignees.include?(assigned_to_id)
    errors.add(:base, 'يرجى اختيار الإدارة المعنية كمحال إليه.')
    return
  end
end

routing_value = custom_field_value(routing_field_id).to_s
target_assignee_id = case status_id
                     when *statuses_routed_by_field
                       assignee_by_field[routing_value]
                     when 41
                       secondary_value = custom_field_value(secondary_field_id).to_s
                       assignee_by_secondary_field[secondary_value] || assignee_by_field[routing_value] || 57
                     else
                       assignee_by_status[status_id]
                     end

# Arzaq: status 43 on direct purchase goes to the loyalty and supply section (236) in these projects.
if status_id == 43 && tracker_id == 162 && %w[dir-2026-10 dir-407 dir-507 dir-508].include?(project&.identifier)
  target_assignee_id = 236
end

self.assigned_to_id = target_assignee_id if target_assignee_id
