# Change the tracker_id number to your bill tracker_id:
if tracker_id==162  && @issue && @issue.priority_id== 2

@company_issue = @issue.parent if @issue.parent
end
