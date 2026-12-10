@Q = @issue.custom_field_value(163).to_i
if @Q == 1 && project.present?
@issue.custom_field_values = { '164' => Issue.where(:tracker_id=>'144', :project_id=>self.project_id).distinct.size}

elsif @Q ==2 && project.present?
@issue.custom_field_values = { '164' => Issue.where(:tracker_id=>'145', :project_id=>self.project_id).distinct.size}

elsif @Q ==3 && project.present?
@issue.custom_field_values = { '164' => Issue.where(:tracker_id=>'146', :project_id=>self.project_id).distinct.size}

elsif @Q==4 && project.present?
@issue.custom_field_values = { '164' => Issue.where(:tracker_id=>'147', :project_id=>self.project_id).distinct.size}

elsif @Q==5 && project.present?
@issue.custom_field_values = { '164' => Issue.where(:tracker_id=>'148', :project_id=>self.project_id).distinct.size}

elsif @Q==6 && project.present?
@issue.custom_field_values = { '164' => Issue.where(:tracker_id=>'149', :project_id=>self.project_id).distinct.size}

elsif @Q==7 && project.present?
@issue.custom_field_values = { '164' => Issue.where(:tracker_id=>'150', :project_id=>self.project_id).distinct.size}

end
