if [239,1, 3, 29, 30,40, 42, 49, 52, 53, 66,78,79,80].include?(status_id)
  if @issue.project&.module_enabled?('tenders') && RedmineMyRules::Services::ProjectAssigneeRouter.project_group_configured?(@issue.project)
    unless RedmineMyRules::Services::ProjectAssigneeRouter.assign_from_project_group_id(@issue)
      return true
    end
  elsif ![241,223,239,240,222,209,210,211,197,196,195,194,193,189,190,191,192,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,46,48,49,51,53,54,55,71,149,305,242].include?(self.assigned_to_id)
    errors.add(:base," يرجى اختيار الادارة المعنية كمحال إليه ")
    return true
  end
end

if [4,5,56,54,43,26,31,18, 19, 20, 21, 22].include?(status_id) 
  user_id = { "25" => 59, "26" => 60, "24" => 58, "23" => 57, "539" => 236 }[custom_field_value(12).to_s]
  @issue.assigned_to_id = user_id if user_id
end


if [9,10,11,12,13,14,15,16,17].include?(status_id) && tracker_id ==121
@issue.assigned_to_id = 70
end
if [9,10,11,12,13,14,15,16,17].include?(status_id) && tracker_id ==122
@issue.assigned_to_id = 69
end
if [9,10,11,12,13,14,15,16,17].include?(status_id) && (tracker_id ==123 || tracker_id == 124 || tracker_id == 232 || tracker_id ==233 || tracker_id ==234 || tracker_id ==235)
  user_id = { "25" => 59, "26" => 60, "24" => 58, "23" => 57 }[custom_field_value(12).to_s]
  @issue.assigned_to_id = user_id if user_id
end

if status_id == 41 
if self.custom_field_value(10) == "18" 
@issue.assigned_to_id = 70  
elsif  self.custom_field_value(10) == "19"  
@issue.assigned_to_id = 69 
else
  user_id = { "25" => 59, "26" => 60, "24" => 58, "23" => 57 }[custom_field_value(12).to_s]
  @issue.assigned_to_id = user_id if user_id
end
end



if status_id == 6 
@issue.assigned_to_id = 70
end
if status_id == 55 
@issue.assigned_to_id = 69
end
if status_id == 2 
@issue.assigned_to_id = 56
end
if status_id == 32 
@issue.assigned_to_id = 61
end
if status_id == 44 
@issue.assigned_to_id = 62
end
if status_id == 36 
@issue.assigned_to_id = 63
end
if status_id == 45 
@issue.assigned_to_id = 72
end
if status_id == 46 
@issue.assigned_to_id = 65
end
if status_id == 47 
@issue.assigned_to_id = 64
end
if status_id == 37 
@issue.assigned_to_id = 66
end
if status_id == 38 
@issue.assigned_to_id = 67
end
if status_id == 39
@issue.assigned_to_id = 68
end
if status_id == 69
@issue.assigned_to_id = 241
end
