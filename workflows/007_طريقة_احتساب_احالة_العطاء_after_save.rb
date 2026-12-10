# Change the tracker_id number to your bill tracker_id:
if tracker_id==126  && @issue

@tender_issue = @issue.parent if @issue.parent
@budget_issue = @tender_issue.parent if @tender_issue.parent

end
