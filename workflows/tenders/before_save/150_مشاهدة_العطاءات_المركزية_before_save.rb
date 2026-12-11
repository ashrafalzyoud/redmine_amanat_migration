if @issue.tracker_id == 121
group = Group.find_by(id:629)
@issue.add_watcher(group) if group && ! @issue.watcher_user_ids.include?(group.id)
end
