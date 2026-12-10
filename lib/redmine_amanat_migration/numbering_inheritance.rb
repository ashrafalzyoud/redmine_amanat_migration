# frozen_string_literal: true

module RedmineAmanatMigration
  # Propagate the three confirmed numbering fields immediately after the
  # user's *normal Redmine Save* of the NEW migration item. Never runs during
  # the migration/copy action, and never changes any financial custom field.
  #
  # Uses the CURRENT parent_id hierarchy, not the migration's mapping JSON:
  #   new payment item -> all directly attached new companies -> their payments.
  # The service deliberately uses direct custom_values SQL writes (no Issue or
  # CustomValue model save) to avoid unrelated custom workflows and callbacks.
  class NumberingInheritance
    SCENARIOS = %w[companies_only open_only closed_only mixed].freeze

    # The three numbers currently stored for +issue_id+ ({field_id => value}).
    # One query. Used to detect whether a Save actually changed them.
    def self.stored_numbers(issue_id, ids: FieldIds.numbers)
      CustomValue.where(customized_type: 'Issue', customized_id: issue_id, custom_field_id: ids)
                 .pluck(:custom_field_id, :value).each_with_object({}) { |(fid, v), h| (h[fid.to_i] ||= []) << v.to_s }
                 .transform_values { |list| list.length == 1 ? list.first : list }
    end

    # Propagates the three numbers to the new companies/payments.
    #
    # +previous+ is stored_numbers taken BEFORE the user's Save. When given and
    # the numbers did not change, nothing is written: a number someone fixed by
    # hand on a child is never overwritten by an unrelated later edit of the
    # parent. The first Save always differs (the fields start empty).
    def self.sync!(issue:, user:, previous: nil)
      return nil unless issue && issue.persisted?

      scenario = RunIndex.scenario(issue.id)
      return nil unless scenario && SCENARIOS.include?(scenario)
      run = {'scenario' => scenario}

      # All reads are performed AFTER Redmine has saved the parent's custom
      # fields. If anything is still missing, refuse a silent partial success.
      ids = RunIndex.numbering_fields(issue.id)
      current = stored_numbers(issue.id, ids: ids)
      values = ids.to_h do |field_id|
        found = current[field_id]
        raise Error, "حقل ##{field_id} مكرر بالبند الجديد ##{issue.id}" if found.is_a?(Array)
        value = found.to_s
        raise Error, "حقل ##{field_id} لم يُحفظ في البند الجديد ##{issue.id}" if value.strip.empty?
        [field_id, value]
      end
      return {scenario: scenario, companies: 0, payments: 0, changed: 0, issue_id: issue.id, skipped: true} if previous && previous == current

      # Discover the *actual* companies and payments currently below this new
      # item. Do not copy to old/closed payments under the original item.
      changed = []
      companies = []
      payments = []
      Issue.transaction do
        companies = Issue.where(parent_id: issue.id).order(:id).lock(true).pluck(:id)
        raise Error, "لم يتم العثور على الشركات تحت بند الأمانات الجديد ##{issue.id}" if companies.empty?
        payments = Issue.where(parent_id: companies).order(:id).lock(true).pluck(:id)
        targets = (companies + payments).uniq
        actual_projects = Issue.where(id: targets).pluck(:project_id)
        if actual_projects.size != targets.size || actual_projects.any? { |pid| pid.to_i != issue.project_id.to_i }
          raise Error, 'تم العثور على شركة أو دفعة بمشروع مختلف عن البند الجديد'
        end

        by_target = CustomValue.where(customized_type: 'Issue', customized_id: targets, custom_field_id: ids)
                               .order(:id).lock(true).to_a.group_by(&:customized_id)
        targets.each do |target_id|
          by_field = by_target.fetch(target_id, []).group_by(&:custom_field_id)
          # Snapshot before modifying anything for the per-Issue journal.
          before = JournalWriter.snapshot(target_id)
          dirty = false
          values.each do |field_id, wanted|
            existing = by_field.fetch(field_id, [])
            raise Error, "حقل ##{field_id} مكرر لدى Issue ##{target_id}" if existing.size > 1
            if existing.empty?
              CustomValue.insert_all!([{
                customized_type: 'Issue', customized_id: target_id,
                custom_field_id: field_id, value: wanted
              }])
              dirty = true
            elsif existing.first.value.to_s != wanted
              CustomValue.where(id: existing.first.id).update_all(value: wanted)
              dirty = true
            end
          end
          next unless dirty

          Issue.where(id: target_id).update_all(updated_on: Time.current)
          kind = companies.include?(target_id) ? 'الشركة' : 'الدفعة'
          JournalWriter.write!(issue_id: target_id, user: user,
                               notes: "توريث أرقام البند العام والفرعي والالتزام تلقائياً من بند الأمانات ##{issue.id} إلى #{kind} ##{target_id}",
                               before: before)
          changed << target_id
        end

        # Verify EVERY child and grandchild, including ones that were already
        # correct. Do not claim success if DB customizations discard any value.
        verified = CustomValue.where(customized_type: 'Issue', customized_id: targets, custom_field_id: ids)
                              .pluck(:customized_id, :custom_field_id, :value)
                              .group_by { |target_id, field_id, _| [target_id, field_id] }
        targets.each do |target_id|
          values.each do |field_id, expected|
            stored = verified.fetch([target_id, field_id], []).map(&:last)
            unless stored == [expected]
              raise Error, "فشل توريث الحقل ##{field_id} إلى Issue ##{target_id} بعد الحفظ"
            end
          end
        end
      end
      {scenario: run['scenario'], companies: companies.length, payments: payments.length,
       changed: changed.length, issue_id: issue.id}
    end
  end
end
