return unless persisted?

# Watchers are groups only: no individual user stays on an issue (admins included).
# A removed non-admin person is replaced by his limited groups that are members of the project.
# Groups that can see every issue of this tracker are removed. Limited groups stay.
# Protected: the project's group (custom field 602) on tender trackers and group 629 on tracker 121.
tender_trackers = [121, 122, 123, 124, 232, 233, 234, 235]
protected_ids = []
project_group_id = project.custom_field_value(602).to_i
protected_ids << project_group_id if project_group_id.positive? && tender_trackers.include?(tracker_id.to_i)
protected_ids << 629 if tracker_id.to_i == 121

member_roles = lambda do |group_id|
  (Member.find_by(project_id: project_id, user_id: group_id)&.roles || []).to_a
end

# A principal who can see every issue for this tracker does not need to watch it.
can_view_all = lambda do |principal|
  roles = if principal.is_a?(Group)
            member_roles.call(principal.id)
          else
            principal.roles_for_project(project)
          end

  roles.any? do |role|
    role.issues_visibility == 'all' && role.permissions_tracker?(:view_issues, tracker)
  end
end

watcher_ids = watchers.pluck(:user_id)
removals = []
additions = []

Principal.where(id: watcher_ids | [assigned_to_id].compact).each do |principal|
  watching = watcher_ids.include?(principal.id)

  if principal.is_a?(Group)
    next if protected_ids.include?(principal.id)

    if can_view_all.call(principal)
      removals << principal.id if watching
    elsif principal.id == assigned_to_id && !watching && principal.givable?
      additions << principal
    end
  elsif principal.is_a?(User) && watching
    removals << principal.id
    next if principal.admin? || can_view_all.call(principal)

    principal.groups.each do |group|
      next if protected_ids.include?(group.id)
      next if member_roles.call(group.id).empty? || can_view_all.call(group)

      additions << group if group.givable?
    end
  end
end

additions.uniq(&:id).each { |group| add_watcher(group) unless watcher_ids.include?(group.id) }

# Groups that must watch: the central tenders group (629), and the project group (602) on the
# tender when one of its items is saved.
central_tender_projects = %w[
  at-16 at-17 at-18 at-19 at-20 at-2026-12 at-2026-13 at-22 at-23 at-25 at-26 at-27 at-30 at-31
  at-554 at-556 at-557 at-819 at-820 at-821 at-822
]
add_group = lambda do |target, group_id|
  group = Group.find_by(id: group_id)
  target.add_watcher(group) if group && !target.watchers.pluck(:user_id).include?(group.id)
end
add_group.call(self, 629) if tracker_id.to_i == 121 && central_tender_projects.include?(project.identifier)
add_group.call(parent, project_group_id) if parent && project_group_id.positive? && tender_trackers.include?(parent.tracker_id.to_i)

if removals.any?
  watchers.where(user_id: removals).delete_all
  watcher_users.reset
end

# Redmine can run its native auto-watcher callback after the create commits.
@redmine_my_rules_watchers_managed = true
