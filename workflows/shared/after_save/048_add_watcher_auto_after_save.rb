if parent_id.present?
if [121,122,123,124, 232, 233, 234, 235].include?parent.tracker_id
group_id = self.project.custom_field_value(602)
unless group_id.present?
  Rails.logger.warn("[redmine_my_rules][watcher] project_field_empty issue_id=#{id.inspect} project_id=#{project_id.inspect} field_id=602")
  return
end
group = Group.find_by(id: group_id)
unless group
  Rails.logger.error("[redmine_my_rules][watcher] group_not_found issue_id=#{id.inspect} project_id=#{project_id.inspect} field_id=602 group_id=#{group_id.inspect}")
  return
end
self.parent.add_watcher(group)
Rails.logger.debug("[redmine_my_rules][watcher] group_added issue_id=#{id.inspect} project_id=#{project_id.inspect} parent_id=#{parent_id.inspect} field_id=602 group_id=#{group.id}")
end
end
