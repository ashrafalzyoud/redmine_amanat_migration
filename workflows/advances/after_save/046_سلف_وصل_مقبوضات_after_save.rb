# Change the tracker_id number to your bill tracker_id:
@ww= @issue.custom_field_value(600).to_i
if tracker_id==161 && @issue && @ww==1

@tender_issue = @issue.parent if @issue.parent
@budget_issue = @tender_issue.parent if @tender_issue.parent

end
