return unless persisted?

# A principal who can see every issue for this tracker does not need to watch it.
can_view_all = lambda do |principal|
  roles = if principal.is_a?(Group)
            Member.find_by(project_id: project_id, user_id: principal.id)&.roles || []
          else
            principal.roles_for_project(project)
          end

  roles.any? do |role|
    role.issues_visibility == 'all' && role.permissions_tracker?(:view_issues, tracker)
  end
end

watcher_ids = watchers.pluck(:user_id)
required_ids = [assigned_to_id, author_id].compact.uniq
removals = []

Principal.where(id: watcher_ids | required_ids).each do |principal|
  next unless principal.is_a?(User) || principal.is_a?(Group)
  next if principal.is_a?(User) && principal.admin?

  watching = watcher_ids.include?(principal.id)
  needs_watcher = required_ids.include?(principal.id) && !can_view_all.call(principal)
  if needs_watcher
    can_watch = principal.is_a?(Group) ? principal.givable? : principal.active?
    add_watcher(principal) if can_watch && !watching
  elsif watching
    removals << principal.id
  end
end

if removals.any?
  watchers.where(user_id: removals).delete_all
  watcher_users.reset
end

# Redmine can run its native auto-watcher callback after the create commits.
@redmine_my_rules_watchers_managed = true
