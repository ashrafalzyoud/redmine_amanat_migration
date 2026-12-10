# Change the tracker_id number to your bill tracker_id:
if tracker_id==128 &&  @issue

@company_issue = @issue.parent if @issue.parent
@tender_issue = @company_issue.parent if @company_issue.parent
@budget_issue = @tender_issue.parent if @tender_issue.parent
end
