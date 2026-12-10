# frozen_string_literal: true
require 'json'
require 'digest'
require 'securerandom'
require 'fileutils'
require 'time'
require_relative 'reversal'
require_relative 'save_feedback'

module RedmineAmanatMigration
  class Engine
    # Redmine normally writes child journals and auto-watches after commit.
    # The migration owns those records and includes them in the rollback snapshot.
    # Limit this to instances saved during migration.
    module MigrationCommitEffects
      private

      def create_parent_issue_journal; end
      def add_auto_watcher; end
    end

    attr_reader :issue_id, :user, :options, :plan, :digest, :root_id

    def initialize(issue_id:, user:, options: Configuration.options, budget_line_id: nil, commitment_number: nil)
      @issue_id = Integer(issue_id)
      @user = user
      @options = options
      @budget_line_id = budget_line_id
      @commitment_number = commitment_number
      @physical_files = []
    end

    def prepare!
      Configuration.validate!(options, required_status_keys: ['item_migrated_status_id'], require_closed_payment_statuses: false)
      @financial_rules = Configuration.financial_rules(options)
      @source = @locked_source || Issue.find(issue_id)
      raise Error, 'عدم تطابق رقم البند المطلوب مع البند الجاري ترحيله' unless @source.id == issue_id
      raise Error, 'هذه العملية متاحة لبند العمل تحت العطاء فقط، تحقق من إعدادات النوع والأب' unless Configuration.eligible_item?(@source, options)
      raise Error, 'بند التسديد سبق ترحيله' if @source.status_id == Configuration.status_id_for('item_migrated_status_id', options)
      raise Error, 'هذا البند سبق ترحيله؛ يمنع تكرار العملية' if run_exists?
      raise Error, 'لا توجد صلاحية لإجراء الترحيل' unless Configuration.role_allowed?(user, @source.project, options)
      FieldIds.validate!(options)
      verify_database_safety!

      @companies = Issue.where(parent_id: @source.id).order(:id).to_a
      wrong = @companies.reject { |x| Configuration.child_matches_role?(x, 'company_tracker_id', options) }
      # Companies are marked with the same migrated status as the source item.
      old_company_migrated_id = Configuration.status_id_for('item_migrated_status_id', options, strict: false)
      migrated_companies = old_company_migrated_id ? @companies.select { |x| x.status_id == old_company_migrated_id } : []
      raise Error, "يوجد شركات مرحلة سابقاً: #{migrated_companies.map(&:id).join(', ')}" if migrated_companies.any?
      raise Error, "يوجد أبناء غير شركات تحت البند: #{wrong.map(&:id).join(', ')}" if wrong.any?
      payments_by_parent = Issue.where(parent_id: @companies.map(&:id)).order(:id).to_a.group_by(&:parent_id)
      @payments_by_company = {}
      @companies.each do |company|
        descendants = payments_by_parent.fetch(company.id, [])
        wrong = descendants.reject { |x| Configuration.child_matches_role?(x, 'payment_tracker_id', options) }
        raise Error, "يوجد أبناء غير دفعات تحت الشركة ##{company.id}: #{wrong.map(&:id).join(', ')}" if wrong.any?
        @payments_by_company[company.id] = descendants
      end
      payments = @payments_by_company.values.flatten
      has_children = Issue.where(parent_id: payments.map(&:id)).exists? if payments.any?
      raise Error, 'هناك أبناء تحت إحدى الدفعات؛ توقفت العملية لحماية البيانات' if has_children
      ids = [@source.id] + @companies.map(&:id) + payments.map(&:id)
      foreign = Issue.where(id: ids).where.not(project_id: @source.project_id).exists?
      raise Error, 'الشجرة تحتوي Issues من مشاريع مختلفة' if foreign
      check_tree!
      @root_id = @source.root_id
      raise Error, 'شجرة ضخمة فوق الحد المضبوط للبلجن' if Issue.where(root_id: @root_id).count > options.fetch('max_tree_nodes', '10000').to_i

      # Lock existing members for the duration of a transactional run. GET preview
      # runs outside a transaction and does not hold these locks.
      if conn.transaction_open?
        Issue.where(id: ids).order(:id).lock(true).load
        CustomValue.where(customized_type: 'Issue', customized_id: ids).order(:id).lock(true).load
        Attachment.where(container_type: 'Issue', container_id: ids).order(:id).lock(true).load
        ([@source] + @companies + payments).each(&:reload)
        raise Error, 'تغير مكان البند أثناء تجهيز العملية' unless @source.root_id == @root_id
        raise Error, 'تغير أب إحدى الشركات' unless @companies.all? { |c| c.parent_id == @source.id }
        @payments_by_company.each do |company_id, entries|
          raise Error, 'تغير أب إحدى الدفعات' unless entries.all? { |p| p.parent_id == company_id }
        end
      end
      raise Error, 'تغيّر عدد الشركات أثناء تجهيز العملية' unless Issue.where(parent_id: @source.id).count == @companies.length
      @companies.each do |co|
        raise Error, "تغيرت دفعات الشركة ##{co.id}" unless Issue.where(parent_id: co.id).count == @payments_by_company.fetch(co.id).length
      end
      # Two queries for the whole tree instead of two per issue.
      loaded = Issue.where(id: ids).includes(:status).index_by(&:id)
      values_by_issue = raw_rows('custom_values', 'customized_type=? AND customized_id IN (?)', 'Issue', ids)
                        .group_by { |r| r['customized_id'].to_i }
      @issue_snapshots = ids.sort.each_with_object({}) do |id, result|
        obj = loaded.fetch(id) { raise ActiveRecord::RecordNotFound, "Issue ##{id}" }
        result[id] = { id: id, status_id: obj.status_id, cf: financial_values(values_by_issue[id] || [], id),
                       redmine_closed: obj.status.respond_to?(:is_closed?) && obj.status.is_closed? }
      end
      inputs = @companies.map do |company|
        { issue: @issue_snapshots.fetch(company.id), payments: @payments_by_company.fetch(company.id).map { |p| @issue_snapshots.fetch(p.id) } }
      end
      closed_ids = payments.empty? ? [] : Configuration.validated_closed_statuses(options)
      canceled_payment_ids = Configuration.canceled_payment_status_ids
      # Resolve only the statuses used in this particular case. A no-company
      # item must not be blocked by an irrelevant company status.
      probe = Planner.new(item: @issue_snapshots.fetch(issue_id), companies: inputs,
                          closed_ids: closed_ids, options: {}, canceled_ids: canceled_payment_ids)
      excluded_company_status_ids = Configuration.excluded_company_status_ids(options)
      # Fully-paid and terminated companies are never migrated in any scenario.
      if %i[companies_only open_only].include?(probe.scenario)
        unless excluded_company_status_ids.empty?
          keep = inputs.reject { |company| excluded_company_status_ids.include?(company.fetch(:issue).fetch(:status_id).to_i) }
          @excluded_company_ids = inputs.map { |company| company.fetch(:issue).fetch(:id) } - keep.map { |company| company.fetch(:issue).fetch(:id) }
          @excluded_company_ids_with_payments = @excluded_company_ids.flat_map do |company_id|
            [company_id] + @payments_by_company.fetch(company_id).map(&:id)
          end
          @companies.select! { |company| keep.any? { |input| input.fetch(:issue).fetch(:id) == company.id } }
          @payments_by_company.select! { |company_id, _| keep.any? { |input| input.fetch(:issue).fetch(:id) == company_id } }
          inputs = keep
          raise Error, 'كل الشركات مسددة كلياً أو مفسوخة؛ لا توجد شركات مؤهلة للترحيل' if inputs.empty?
        end
      end
      # Case 4 is computed from the selected issue's OWN descendants, never
      # other payment items under the tender. Fully closed companies are not
      # copied, changed, added to totals, or journaled. Keep discovery and
      # locks above intact so the classification remains correct.
      if probe.scenario == :closed_only
        finished_id = Configuration.status_id_for('company_fully_paid_status_id', options)
        case_four_probe = Planner.new(item: @issue_snapshots.fetch(issue_id), companies: inputs,
          closed_ids: closed_ids, options: {company_fully_paid_status_id: finished_id,
            company_excluded_status_ids: excluded_company_status_ids}, canceled_ids: canceled_payment_ids)
        inputs = case_four_probe.case_four_companies
        raise Error, 'كل الشركات مغلقة أو مسددة بالكامل؛ لا يوجد مبلغ لترحيله في هذا البند' if inputs.empty?
        keep = inputs.map { |c| c.fetch(:issue).fetch(:id) }
        @excluded_case_four_company_ids = @companies.reject { |company| keep.include?(company.id) }.map(&:id)
        @excluded_case_four_ids = @excluded_case_four_company_ids.flat_map do |company_id|
          [company_id] + @payments_by_company.fetch(company_id).map(&:id)
        end
        @companies = @companies.select { |company| keep.include?(company.id) }
        @payments_by_company.select! { |company_id, _| keep.include?(company_id) }
      end
      if probe.scenario == :mixed
        finished_id = Configuration.status_id_for('company_fully_paid_status_id', options, strict: false)
        mixed_probe = Planner.new(item: @issue_snapshots.fetch(issue_id), companies: inputs,
          closed_ids: closed_ids, options: {company_fully_paid_status_id: finished_id,
            company_excluded_status_ids: excluded_company_status_ids}, scenario: :mixed,
          canceled_ids: canceled_payment_ids)
        inputs = inputs.select { |company| mixed_probe.mixed_company_eligible?(company) }
        keep = inputs.map { |c| c.fetch(:issue).fetch(:id) }
        @excluded_mixed_company_ids = @companies.map(&:id) - keep
        @excluded_mixed_ids = @excluded_mixed_company_ids.flat_map do |company_id|
          [company_id] + @payments_by_company.fetch(company_id).map(&:id)
        end
        @companies.select! { |company| keep.include?(company.id) }
        @payments_by_company.select! { |company_id, _| keep.include?(company_id) }
        raise Error, 'جميع الشركات مغلقة أو مسددة بالكامل، لا توجد شركات لترحيلها' if inputs.empty?
      end
      # Only write/journal/copy the selected item and the eligible descendants.
      @all_original_ids = [issue_id] + @companies.map(&:id) + @payments_by_company.values.flatten.map(&:id)
      planner_options = { item_migrated_status_id: Configuration.status_id_for('item_migrated_status_id', options) }
      planner_options[:company_excluded_status_ids] = excluded_company_status_ids
      if %i[companies_only open_only mixed].include?(probe.scenario)
        planner_options[:company_migrated_status_id] = planner_options[:item_migrated_status_id]
      elsif probe.scenario == :closed_only
        planner_options[:company_fully_paid_status_id] = Configuration.status_id_for('company_fully_paid_status_id', options)
        planner_options[:company_migrated_status_id] = planner_options[:item_migrated_status_id]
      end
      # The confirmed savings ID is needed by cases 2 and 3 as before,
      # and by case 4 for the old item, old company, and new item.
      if %i[companies_only open_only closed_only mixed].include?(probe.scenario)
        planner_options[:savings_field_id] = Configuration.savings_field_id(options)
      end
      planner_options[:item_financial_rules] = @financial_rules
      # Preserve the case detected from the ORIGINAL subtree. If the only
      # companies left after excluding finished companies have no payments,
      # this remains case FOUR, NOT case two.
      @plan = Planner.new(item: @issue_snapshots.fetch(issue_id), companies: inputs,
                          closed_ids: closed_ids, options: planner_options,
                          scenario: (%i[closed_only mixed].include?(probe.scenario) ? probe.scenario : nil),
                          canceled_ids: canceled_payment_ids)
      # Preserve the original subject exactly. Classify only the NEW issue as
      # Amanat; do not modify the old item's subject, tracker or budget class.
      # Confirmed numbering IDs apply to cases 2-5 for auto-propagation to
      # new companies and payments; leave case 1's established flow intact.
      @budget_line = BudgetLineCatalog.find(@source, @budget_line_id, user: user,
                                            lock: conn.transaction_open?)
      raise ConfigurationError, 'اختر سجل موقف مالي الإدارة #184 المطابق من القائمة في مشروعك' unless @budget_line
      transformation_settings = options.merge(
        'selected_amanat_tracker_id' => @budget_line.fetch(:tracker_id).to_s,
        'amanat_general_field_id' => FieldIds[:number_general].to_s,
        'amanat_sub_field_id' => FieldIds[:number_sub].to_s,
        'amanat_commitment_field_id' => FieldIds[:number_commitment].to_s
      )
      @item_transformation = ItemTransformation.resolve(@source, transformation_settings,
                                                        budget_line: @budget_line,
                                                        commitment_number: @commitment_number)
      validate_financial_target!
      @item_transformation[:budget_line] = @budget_line.slice(:id, :tracker_id, :tracker_name,
                                                              :subject, :general_label, :sub_label)
      rule_targets = @financial_rules.values.flat_map { |sides| sides.values.flat_map { |rules| rules.reject { |_id, action| action.to_s.empty? || action == 'default' }.keys } }.map(&:to_i)
      protected_ids = @item_transformation.fetch(:manual_fields_to_clear) + @item_transformation.fetch(:custom_values).keys
      if %i[companies_only open_only closed_only mixed].include?(probe.scenario) && protected_ids.include?(planner_options.fetch(:savings_field_id))
        raise ConfigurationError, 'حقل الوفر المالي لا يمكن أن يكون حقل ترقيم أو تصنيف'
      end
      raise ConfigurationError, "لا يجوز استخدام حقول التصنيف والترقيم كحقول مالية" if (rule_targets & protected_ids).any?
      ensure_files_present!(@all_original_ids)
      verify_extra_tables!
      @relation_count = relation_count
      source_digest = snapshot_digest(loaded, values_by_issue)
      selection_digest = [@budget_line.fetch(:id), @budget_line.fetch(:tracker_id),
                          @budget_line.fetch(:general_value), @budget_line.fetch(:sub_value),
                          @commitment_number.to_s.strip].join("\0")
      @digest = Digest::SHA256.hexdigest([source_digest, selection_digest].join("\0"))
      self
    end

    def summary
      raise Error, 'يجب تجهيز المعاينة أولاً' unless plan
      item_old_changes = plan.item_old
      item_status_before = @source.status_id
      item_status_after = item_old_changes.fetch(:status_id, item_status_before)
      numbering_values = @item_transformation.fetch(:numbering_values)
      budget_field_id = FieldIds[:budget_class]
      budget_change = { budget_field_id => @item_transformation.fetch(:custom_values).fetch(budget_field_id) }.merge(numbering_values)
      new_item_changes = plan.item_new.merge(@item_transformation.fetch(:custom_values))
      @item_transformation.fetch(:manual_fields_to_clear).each { |field_id| new_item_changes[field_id] = '' }
      new_item_changes.merge!(numbering_values)
      status_ids = [item_status_before, item_status_after]
      excluded_company_ids = [@excluded_company_ids, @excluded_mixed_company_ids,
        @excluded_case_four_company_ids].compact.flatten.uniq
      status_ids.concat(excluded_company_ids.filter_map { |id| @issue_snapshots.dig(id, :status_id) })
      plan.companies.each do |company|
        original_status = company.fetch(:issue).fetch(:status_id)
        status_ids << original_status << plan.company_old(company).fetch(:status_id, original_status)
        status_ids.concat(company.fetch(:payments).map { |payment| payment.fetch(:status_id) })
      end
      status_names = IssueStatus.where(id: status_ids.compact.uniq).pluck(:id, :name).to_h
      status_info = ->(id) { { id: id, name: status_names[id.to_i] } }
      result = { source_issue_id: issue_id, project_id: @source.project_id, parent_issue_id: @source.parent_id,
        scenario: Planner::CASES.fetch(plan.scenario), scenario_key: plan.scenario.to_s,
        digest: digest, counts: plan.totals,
        item_statuses: {
          original_before: status_info.call(item_status_before),
          original_after: status_info.call(item_status_after),
          new_item: status_info.call(item_status_before)
        },
        originals: plan.companies.map do |c|
          source_company = c.fetch(:issue)
          original_status = source_company.fetch(:status_id)
          old_company_changes = plan.company_old(c)
          new_company_status = original_status
          old_company_status_after = old_company_changes.fetch(:status_id, original_status)
          {
            company_id: source_company.fetch(:id),
            original_status: status_info.call(original_status),
            original_status_after: status_info.call(old_company_status_after),
            new_status: status_info.call(new_company_status),
            old_action: company_migration_action(plan.scenario),
            new_action: 'إنشاء نسخة جديدة للشركة تحت بند الأمانات مع الاحتفاظ بحالتها الحالية',
            old_fields_after: old_company_changes, new_fields_after: plan.company_new(c).merge(budget_change),
            payments: c.fetch(:payments).map do |payment|
              status_id = payment.fetch(:status_id)
              is_closed = plan.closed?(payment)
              {
                id: payment.fetch(:id), closed: is_closed,
                status_before: status_info.call(status_id),
                status_after: status_info.call(status_id),
                action: is_closed ? 'تبقى تحت الشركة القديمة بالحالة نفسها' : 'تنتقل الدفعة نفسها إلى الشركة الجديدة مع الاحتفاظ بالحالة نفسها',
                field_changes: plan.payment_update(c, payment).merge(is_closed ? {} : budget_change)
              }
            end
          }
        end,
        old_item_changes: item_old_changes, new_item_changes: new_item_changes,
        new_amanat_item: @item_transformation,
        files_to_duplicate: @file_count, relations_to_duplicate: @relation_count, extra_tables: Configuration.extra_links(options) }
      if plan.scenario == :closed_only
        result[:excluded_closed_company_ids] = @excluded_case_four_company_ids || []
        result[:selected_item_only] = true
      end
      result[:excluded_mixed_company_ids] = @excluded_mixed_company_ids if plan.scenario == :mixed
      if excluded_company_ids.any?
        result[:excluded_company_ids] = excluded_company_ids
        result[:excluded_companies] = excluded_company_ids.map do |id|
          snapshot = @issue_snapshots.fetch(id)
          reason = if Array(@excluded_company_ids).include?(id)
                     'حالة الشركة مستثناة من الترحيل'
                   elsif Array(@excluded_case_four_company_ids).include?(id)
                     'الشركة مغلقة بالكامل أو لا يوجد رصيد متبقٍ قابل للترحيل'
                   else
                     'الشركة مسددة بالكامل أو مستثناة في هذا المسار'
                   end
          { id: id, status: status_info.call(snapshot[:status_id]), reason: reason }
        end
      end

      preview_change_sets = [result[:old_item_changes], result[:new_item_changes]]
      result[:originals].each do |company|
        preview_change_sets << company[:old_fields_after] << company[:new_fields_after]
        company[:payments].each { |payment| preview_change_sets << payment[:field_changes] }
      end
      preview_field_ids = preview_change_sets.compact.flat_map do |changes|
        changes.keys.filter_map { |key| Integer(key, exception: false) unless key.to_s == 'status_id' }
      end.uniq
      preview_issue_ids = [issue_id] + result[:originals].flat_map do |company|
        [company[:company_id]] + company[:payments].map { |payment| payment[:id] }
      end
      preview_values = CustomValue.where(customized_type: 'Issue', customized_id: preview_issue_ids.uniq,
                                         custom_field_id: preview_field_ids)
                                  .pluck(:customized_id, :custom_field_id, :value)
                                  .each_with_object({}) do |(record_id, field_id, value), values|
        (values[record_id.to_i] ||= {})[field_id.to_i] = value
      end
      before_fields = lambda do |record_id, changes|
        changes.each_with_object({}) do |(key, _value), before|
          next if key.to_s == 'status_id'

          field_id = Integer(key, exception: false)
          before[field_id] = preview_values.fetch(record_id.to_i, {}).fetch(field_id, nil) if field_id
        end
      end
      result[:old_item_fields_before] = before_fields.call(issue_id, result[:old_item_changes])
      result[:new_item_fields_before] = before_fields.call(issue_id, result[:new_item_changes])
      result[:originals].each do |company|
        company[:old_fields_before] = before_fields.call(company[:company_id], company[:old_fields_after])
        company[:new_fields_before] = before_fields.call(company[:company_id], company[:new_fields_after])
        company[:payments].each do |payment|
          payment[:fields_before] = before_fields.call(payment[:id], payment[:field_changes])
        end
      end
      result
    end

    def company_migration_action(scenario)
      case scenario
      when :companies_only then 'تتغير حالة الشركة القديمة إلى حالة الترحيل وتُحدّث حقولها المالية حسب الخطة'
      when :open_only then 'تتغير حالة الشركة القديمة إلى حالة الترحيل وتُنقل الدفعات المفتوحة'
      when :closed_only then 'تتغير حالة الشركة القديمة إلى حالة الترحيل مع إبقاء الدفعات المغلقة دون تغيير'
      when :mixed then 'تتغير حالة الشركة القديمة إلى حالة الترحيل؛ تنتقل المفتوحة وتبقى المغلقة كما هي'
      else 'لا توجد شركة في هذا المسار'
      end
    end

    def execute_direct!
      # No stale GET preview is necessary: obtain locks, read the entire source
      # subtree, execute, verify and audit within ONE DB transaction.
      execute!(expected_digest: nil)
    end

    def execute!(expected_digest: nil)
      if expected_digest && !expected_digest.to_s.match?(/\A[0-9a-f]{64}\z/)
        raise StalePreview, 'رمز المعاينة غير صحيح'
      end
      @physical_files = []
      result = nil
      begin
        source_root_id = Issue.find(issue_id).root_id
        result = RedmineMyRules.with_workflows_suppressed do
          with_issue_tree_transaction do
          # The first nonlocking read in this transaction must follow the tree lock.
          locked_root = Issue.where(id: source_root_id).lock(true).first
          raise Error, 'تعذر قفل جذر شجرة Redmine' unless locked_root
          @locked_source = Issue.lock.find(issue_id)
          raise Error, 'تغير جذر البند؛ أعد فتح صفحة الترحيل' unless @locked_source.root_id == source_root_id
          prepare!
          if expected_digest && digest != expected_digest
            raise StalePreview, 'البيانات تغيرت بعد المعاينة؛ افتح المعاينة مجدداً'
          end

          # Store status and financial data for unrelated sibling items (same
          # tender). The nested-set rebuild can touch lft/rgt of these items,
          # but MUST NEVER change their financial fields or statuses.
          @sibling_proof = sibling_proof
          # For case four also guard excluded fully closed companies/payments.
          @excluded_proof = excluded_case_four_proof
          @excluded_mixed_proof = excluded_mixed_proof
          @excluded_company_proof = financial_state_for(@excluded_company_ids_with_payments || [])

          # Snapshot originals before any direct SQL write for journal details.
          @journal_before = @all_original_ids.to_h { |id| [id, JournalWriter.snapshot(id)] }
          # Preparation uses the administrator or any authorized migrator;
          # capture is independent of reversal permissions.
          @reversal_capture = Reversal.allocate
          @reversal_extra = Configuration.extra_links(options)
          @reversal_before = @reversal_capture.capture(affected_ids: @all_original_ids,
                            new_ids: [], extra: @reversal_extra)
          @mapping = {}
          @custom_value_mapping = {}
          @attachment_mapping = {}
          parent_fields_before = Reversal.ancestor_fields(@source)
          successor_ids = scheduled_successors(@all_original_ids + parent_fields_before.keys.map(&:to_i))
          successor_dates = scheduled_dates(successor_ids)
          requested_changes = plan.item_new.merge(@item_transformation.fetch(:custom_values))
          @item_transformation.fetch(:manual_fields_to_clear).each { |field_id| requested_changes[field_id] = '' }
          numbering_values = @item_transformation.fetch(:numbering_values)
          requested_changes.merge!(numbering_values)
          budget_field_id = FieldIds[:budget_class]
          budget_value = @item_transformation.fetch(:custom_values).fetch(budget_field_id)
          budget_change = { budget_field_id => budget_value }.merge(numbering_values)

          @mapping[@source.id] = duplicate_issue!(@source, @source.parent_id,
            amanat_item: @item_transformation, changes: requested_changes)
          companies_by_id = @companies.index_by(&:id)
          plan.companies.each do |company_plan|
            id = company_plan.fetch(:issue).fetch(:id)
            original = companies_by_id.fetch(id)
            @mapping[id] = duplicate_issue!(original, @mapping.fetch(@source.id),
              changes: plan.company_new(company_plan).merge(budget_change))
          end

          duplicate_all_attachments!
          duplicate_watchers! if options['copy_watchers'].to_s == '1'
          duplicate_issue_relations!
          duplicate_explicit_links!

          plan.companies.each do |company|
            old_co = company.fetch(:issue).fetch(:id)
            new_co = @mapping.fetch(old_co)
            company.fetch(:payments).each do |payment|
              next unless plan.move?(payment)
              payment_id = payment.fetch(:id)
              move_payment!(payment_id, new_co)
              # Move the original payment with its status intact, while applying
              # the budget classification and general/sub/commitment numbers.
              changes = plan.payment_update(company, payment).merge(budget_change)
              apply_issue_fields!(payment_id, changes)
              verify_fields!(payment_id, changes)
            end
            apply_issue_fields!(old_co, plan.company_old(company))
            recalculate_migration_parent!(old_co)
          end
          apply_issue_fields!(issue_id, plan.item_old)
          # Status writes use the financial path, so finish Redmine's parent
          # calculations before recording the reversal baseline.
          recalculate_migration_parent!(issue_id)
          new_company_ids = @mapping.values - [@mapping.fetch(issue_id)]
          new_company_ids.each { |id| verify_fields!(id, budget_change) }
          verify_original_relations!
          unless successor_dates == scheduled_dates(successor_ids)
            raise Error, 'غيّر Redmine تواريخ بند مرتبط خارج الترحيل؛ أُلغيت العملية لحماية البند'
          end
          @ancestor_fields = {
            'before' => parent_fields_before,
            'after' => Reversal.ancestor_fields(@source)
          }
          verify_result!
          raise Error, 'تغيرت بيانات بند شقيق خارج نطاق الترحيل' unless @sibling_proof == sibling_proof
          raise Error, 'تغيرت شركة أو دفعة مغلقة مستثناة' unless @excluded_proof == excluded_case_four_proof
          raise Error, 'تغيرت شركة مغلقة مستثناة في الحالة الخامسة' unless @excluded_mixed_proof == excluded_mixed_proof
          raise Error, 'تغيرت شركة مسددة أو مفسوخة مستثناة' unless @excluded_company_proof == financial_state_for(@excluded_company_ids_with_payments || [])

          numbering_ids = @item_transformation.fetch(:required_field_ids)
          report = summary.merge(required_field_ids: numbering_ids, numbering_field_ids: numbering_ids,
                                 decision_number: @item_transformation[:decision_number],
                                 new_issue_id: @mapping.fetch(issue_id),
                                 mapping: @mapping, moved_payment_ids: moved_payment_ids,
                                 physical_files_copied: @physical_files.length,
                                 executed_at: Time.current.iso8601, executed_by: user.id)
          migration_run_id = record_run!(report)
          record_financial_snapshot!(migration_run_id)
          record_migration_journals!
          save_reversal_snapshot!
            report
          end
        end
        raise Error, I18n.t(:amanat_save_rejected_without_details) unless result
      rescue Exception
        @physical_files.each { |path| FileUtils.rm_f(path) }
        raise
      ensure
        @locked_source = nil
      end
      RunIndex.invalidate!
      result = result.merge(financial_refresh: PostMigrationRefresh.call(
        issue_ids: [issue_id, result[:new_issue_id] || result['new_issue_id']], operation: 'migration',
        financial_position_ids: [@budget_line.fetch(:id)],
        financial_reserve_ids: { @budget_line.fetch(:id) => @annual_reserve_id }
      ))
      result
    end

    private

    # The destination is not ready for migration unless it can participate in
    # the same financial chain used by My Rules after an ordinary edit:
    # selected Tracker 184 position -> matching Tracker 212 annual reserve.
    # Run during preview and again inside execute!'s transaction, before writes.
    def validate_financial_target!
      position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
      position = Issue.find_by(id: @budget_line.fetch(:id), project_id: @source.project_id,
                               tracker_id: position_tracker_id)
      raise ConfigurationError, 'تعذر قراءة موقف مالي الإدارة المختار من المشروع' unless position

      destination_tracker_id = @budget_line.fetch(:tracker_id).to_i
      trust_item = RedmineMyRules::Configuration.tender_tracker_ids(:trust).include?(destination_tracker_id)
      fields = RedmineMyRules::Configuration
      match_field_id = fields.id(:fields, trust_item ? :tender_budget_key : :tender_tracker_type)
      match_value = if trust_item
                      existing_key = @source.custom_field_value(match_field_id).to_s.strip
                      if existing_key.present?
                        existing_key
                      else
                      general_id = FieldIds[:number_general]
                      sub_id = FieldIds[:number_sub]
                      general = CustomFieldEnumeration.find_by(id: @item_transformation.fetch(:numbering_values).fetch(general_id).to_s,
                                                               custom_field_id: general_id)&.name.to_s
                      sub = CustomFieldEnumeration.find_by(id: @item_transformation.fetch(:numbering_values).fetch(sub_id).to_s,
                                                           custom_field_id: sub_id)&.name.to_s
                      raise ConfigurationError, 'رقما البند العام والفرعي لا يطابقان خيارات الموازنة المعرفة؛ تعذر تحديد موقف 184 الذي ستستخدمه قواعد التحديث' if general.blank? || sub.blank?
                      "#{general}#{sub}".to_i.to_s
                      end
                    else
                      destination_tracker_id.to_s
                    end
      matched_position = Issue.joins(:custom_values)
                              .where(project_id: @source.project_id, tracker_id: position_tracker_id,
                                     custom_values: { custom_field_id: match_field_id, value: match_value })
                              .order(:id).first
      unless matched_position && matched_position.id == position.id
        actual_id = matched_position&.id
        raise ConfigurationError, "موقف الإدارة المختار ##{position.id} ليس الموقف الذي ستطابقه قواعد التحديث (المطابق المتوقع: #{actual_id || 'غير موجود'}). راجع مفتاح المطابقة # #{match_field_id} قبل الترحيل"
      end

      annual_budget_field_id = fields.id(:fields, :reserve_amount)
      annual_budget = position.custom_field_value(annual_budget_field_id).to_s.strip
      unless Float(annual_budget, exception: false)&.positive?
        raise ConfigurationError, "لا يمكن الترحيل: موقف مالي الإدارة ##{position.id} لا يحتوي مخصصاً سنوياً موجباً في الحقل ##{annual_budget_field_id}؛ أضف المخصص ثم أعد المعاينة"
      end

      remaining_field_id = fields.id(:fields, :remaining_budget)
      remaining = position.custom_field_value(remaining_field_id).to_s.strip
      if Float(remaining, exception: false)&.negative?
        raise ConfigurationError, "لا يمكن الترحيل: المتبقي في موقف الإدارة ##{position.id} سالب (الحقل ##{remaining_field_id}). راجع المخصص والمرصود قبل الترحيل"
      end

      bucket_field_id = fields.id(:fields, trust_item ? :trust_annual_bucket : :tender_annual_bucket)
      bucket_value = position.custom_field_value(bucket_field_id).to_s.strip
      raise ConfigurationError, "لا يمكن الترحيل: حقل سنة المخصص ##{bucket_field_id} فارغ في موقف الإدارة ##{position.id}" if bucket_value.empty?

      reserve_tracker_id = fields.id(:trackers, :tender_annual_reserve)
      reserves = Issue.joins(:custom_values)
                      .where(tracker_id: reserve_tracker_id,
                             custom_values: { custom_field_id: bucket_field_id, value: bucket_value })
                      .where.not(project_id: position.project_id)
                      .order(:id)
      reserves = reserves.lock(true) if Issue.connection.transaction_open?
      reserve = reserves.first
      raise ConfigurationError, "لا يوجد مخصص سنوي Tracker 212 مطابق لموقف الإدارة ##{position.id} (الحقل ##{bucket_field_id} = #{bucket_value})؛ لا يمكن الترحيل قبل إنشاء/ربط المخصص" unless reserve

      total_field_id = fields.id(:fields, :annual_reserve_total)
      reserve_total = reserve.custom_field_value(total_field_id).to_s.strip
      unless Float(reserve_total, exception: false)&.positive?
        raise ConfigurationError, "المخصص السنوي ##{reserve.id} لا يحتوي قيمة موجبة في الحقل ##{total_field_id}؛ لا يمكن الترحيل قبل استكمال بيانات المخصص"
      end
      @annual_reserve_id = reserve.id
      true
    end

    def with_issue_tree_transaction(&block)
      if conn.adapter_name.match?(/mysql/i) && Issue.respond_to?(:with_advisory_lock_result)
        lock = Issue.with_advisory_lock_result('lock_issues', timeout_seconds: 30) do
          Issue.transaction(&block)
        end
        raise Error, 'شجرة بنود Redmine قيد التعديل؛ أعد المحاولة بعد تحديث الصفحة' unless lock.lock_was_acquired?
        lock.result
      else
        Issue.transaction(&block)
      end
    end

    def conn
      Issue.connection
    end

    def qt(name)
      conn.quote_table_name(name)
    end

    def qc(name)
      conn.quote_column_name(name)
    end

    def val(v)
      conn.quote(v)
    end

    def raw_rows(table, condition, *arguments)
      sql = ActiveRecord::Base.send(:sanitize_sql_array, ["SELECT * FROM #{qt(table)} WHERE #{condition}", *arguments])
      conn.select_all(sql).to_a
    end

    def insert_row!(table, attrs)
      raise Error, "لا بيانات للإدخال في #{table}" if attrs.empty?
      cols = attrs.keys.map { |x| qc(x) }.join(', ')
      vals = attrs.values.map { |x| val(x) }.join(', ')
      id = conn.insert("INSERT INTO #{qt(table)} (#{cols}) VALUES (#{vals})", 'Amanat SQL insert', 'id')
      raise Error, "فشل توليد ID في #{table}" unless id.to_i.positive?
      id.to_i
    end

    def update_row!(table, id, changes)
      return if changes.empty?
      sql = changes.map { |key, value| "#{qc(key)}=#{val(value)}" }.join(', ')
      conn.update("UPDATE #{qt(table)} SET #{sql} WHERE #{qc('id')}=#{val(id)}", 'Amanat SQL update')
    end

    def run_exists?
      conn.data_source_exists?('amanat_migration_runs') &&
        conn.select_value("SELECT COUNT(*) FROM #{qt('amanat_migration_runs')} WHERE source_issue_id=#{val(issue_id)}").to_i.positive?
    end

    def check_tree!
      %w[root_id lft rgt parent_id].each do |col|
        raise ConfigurationError, "حقل #{col} مفقود من issues" unless Issue.column_names.include?(col)
      end
      root = Issue.find(@source.root_id)
      raise Error, 'الشجرة الأصلية غير سليمة (root)' unless root.id == root.root_id && root.parent_id.nil?
      members = [@source] + @companies + @payments_by_company.values.flatten
      members.each do |node|
        raise Error, "root_id غير سليم للـIssue ##{node.id}" unless node.root_id == root.id
        raise Error, "lft/rgt غير سليمة للـIssue ##{node.id}" unless node.lft && node.rgt && node.lft < node.rgt
        parent = Issue.find(node.parent_id)
        raise Error, "Issue ##{node.id} خارج حدود الأب" unless parent.lft < node.lft && parent.rgt > node.rgt
      end
    end

    def financial_values(rows, id)
      data = {}
      rows.each do |r|
        field_id = r.fetch('custom_field_id').to_i
        if Planner::FIELDS.values.include?(field_id) || financial_rule_field_ids.include?(field_id)
          raise Error, "حقل مالي مكرر ##{field_id} في Issue ##{id}" if data.key?(field_id)
          data[field_id] = r['value'].to_s
        end
      end
      data
    end

    def financial_rule_field_ids
      @financial_rule_field_ids ||= @financial_rules.values.flat_map do |sides|
        sides.values.flat_map do |rules|
          rules.flat_map do |target, action|
            next [] if action.to_s.empty? || action == 'default'
            [target.to_i, (action.start_with?('field:') ? action.delete_prefix('field:').to_i : target.to_i)]
          end
        end
      end.uniq
    end

    def snapshot_digest(loaded, values_by_issue)
      attachments_by_issue = raw_rows('attachments', 'container_type=? AND container_id IN (?)', 'Issue', loaded.keys)
                             .group_by { |row| row['container_id'].to_i }
      issues = loaded.keys.sort.map do |id|
        [id, loaded.fetch(id).attributes.sort,
         values_by_issue.fetch(id, []).map(&:sort).sort_by(&:to_s),
         attachments_by_issue.fetch(id, []).map(&:sort).sort_by(&:to_s)]
      end
      related = conn.select_all("SELECT * FROM #{qt('issue_relations')} WHERE issue_from_id IN (#{@all_original_ids.join(',')}) OR issue_to_id IN (#{@all_original_ids.join(',')}) ORDER BY id").to_a
      file_rows = @attachments.map { |a| a.attributes.sort }
      extra_rows = Configuration.extra_links(options).map do |table, col|
        [table, raw_rows(table, "#{qc(col)} IN (#{@all_original_ids.join(',')})").map(&:sort).sort_by(&:to_s)]
      end
      Digest::SHA256.hexdigest(Marshal.dump([issues, related, file_rows, extra_rows, options.sort,
                                            @item_transformation, plan.item_old, plan.item_new]))
    end

    def ensure_files_present!(ids)
      copy_ids = [@source.id] + @companies.map(&:id)
      @attachment_field_ids = IssueCustomField.where(field_format: 'attachment').pluck(:id)
      @file_custom_values = CustomValue.where(customized_type: 'Issue', customized_id: copy_ids,
                                             custom_field_id: @attachment_field_ids).to_a
      cv_ids = CustomValue.where(customized_type: 'Issue', customized_id: copy_ids).pluck(:id)
      @attachments = Attachment.where(container_type: 'Issue', container_id: copy_ids).to_a +
                     Attachment.where(container_type: 'CustomValue', container_id: cv_ids).to_a
      @attachments = @attachments.uniq(&:id).sort_by(&:id)
      @file_custom_values.each do |cv|
        next if cv.value.to_s.empty?
        attachment = @attachments.find { |a| a.id.to_s == cv.value.to_s }
        unless attachment && attachment.container_type == 'CustomValue' && attachment.container_id == cv.id
          raise Error, "ارتباط وثيقة غير سليم في الحقل ##{cv.custom_field_id} للبند ##{cv.customized_id}؛ أصلح المصدر قبل النسخ"
        end
      end
      @file_count = @attachments.size
      @attachments.each do |attachment|
        src = attachment.diskfile
        unless src && File.file?(src)
          raise Error, "ملف المرفق ##{attachment.id} (#{attachment.filename}) غير موجود أو مساره غير متاح لخدمة Redmine. لا يمكن إنشاء نسخة كاملة؛ افحص المرفق بأداة diagnose_attachment.rb"
        end
        unless File.readable?(src)
          raise Error, "ملف المرفق ##{attachment.id} موجود لكن خدمة Redmine لا تملك صلاحية قراءته؛ افحص الصلاحيات قبل الترحيل"
        end
        raise Error, "مجلد المرفقات غير قابل للكتابة: #{File.dirname(src)}" unless File.writable?(File.dirname(src))
      end
      Attachment.where(id: @attachments.map(&:id)).order(:id).lock(true).load if conn.transaction_open?
    end

    def verify_extra_tables!
      Configuration.extra_links(options).each do |table, col|
        raise ConfigurationError, "جدول الربط #{table} غير موجود" unless conn.data_source_exists?(table)
        cols = conn.columns(table).map(&:name)
        raise ConfigurationError, "#{table} يحتاج id و #{col}" unless (['id', col] - cols).empty?
        # Reject unusual tables with a different primary key layout.
        raise ConfigurationError, "المفتاح الرئيسي في #{table} ليس id" unless conn.primary_key(table) == 'id'
      end
    end

    def verify_database_safety!
      adapter = conn.adapter_name.downcase
      JournalWriter.check_schema!
      tables = %w[issues custom_values attachments watchers issue_relations journals journal_details] + Configuration.extra_links(options).map(&:first)
      triggers = if adapter.include?('postgres')
                   conn.select_values("SELECT tgname FROM pg_trigger JOIN pg_class ON pg_class.oid=tgrelid WHERE NOT tgisinternal AND relname IN (#{tables.map { |t| val(t) }.join(',')})")
                 elsif adapter.include?('mysql')
                   conn.select_values("SELECT trigger_name FROM information_schema.triggers WHERE trigger_schema=DATABASE() AND event_object_table IN (#{tables.map { |t| val(t) }.join(',')})")
                 elsif adapter.include?('sqlite')
                   conn.select_values("SELECT name FROM sqlite_master WHERE type='trigger' AND tbl_name IN (#{tables.map { |t| val(t) }.join(',')})")
                 else
                   raise ConfigurationError, "محرك قاعدة بيانات غير مدعوم للاحتفاظ بالأمان: #{conn.adapter_name}"
                 end
      raise Error, "يوجد DB trigger لا يمكن تجاوزه بأمان: #{triggers.join(', ')}" if triggers.any?
      unless Issue.respond_to?(:rebuild_single_tree!)
        raise ConfigurationError, 'هذه النسخة من Redmine لا تدعم Issue.rebuild_single_tree!؛ راجع توافق البلجن قبل الترحيل'
      end
      raise ConfigurationError, 'شغّل migration الخاصة بالبلجن أولاً' unless conn.data_source_exists?('amanat_migration_runs')
      unless conn.column_exists?('amanat_migration_runs', 'reversal_json') && conn.data_source_exists?('amanat_migration_reversals')
        raise ConfigurationError, 'يجب تشغيل db:migrate_plugins لإضافة سجل التراجع قبل أول ترحيل بهذا الإصدار'
      end
      if adapter.include?('mysql')
        checked_tables = (tables + ['amanat_migration_runs', 'amanat_migration_reversals']).uniq
        list = checked_tables.map { |n| val(n) }.join(',')
        engines = conn.select_rows("SELECT table_name, engine FROM information_schema.tables WHERE table_schema=DATABASE() AND table_name IN (#{list})")
        nontransactional = engines.reject { |(_name, engine)| engine.to_s.casecmp('InnoDB').zero? }
        raise Error, "جداول لا تدعم معاملات InnoDB: #{nontransactional.map(&:first).join(', ')}" if nontransactional.any?
      end
    end

    def duplicate_issue!(old_issue, new_parent_id, amanat_item: nil, changes:)
      attrs = old_issue.attributes.except('id', 'parent_id', 'root_id', 'lft', 'rgt',
                                         'created_on', 'updated_on', 'lock_version')
      if amanat_item
        attrs['subject'] = amanat_item.fetch(:subject)
        attrs['tracker_id'] = amanat_item.fetch(:tracker_id)
      end

      new_issue = Issue.new(attrs)
      new_issue.parent_issue_id = new_parent_id
      source_rows = raw_rows('custom_values', 'customized_type=? AND customized_id=?', 'Issue', old_issue.id)
      by_field = source_rows.group_by { |row| row.fetch('custom_field_id').to_i }
      new_issue.custom_field_values = new_issue.custom_field_values.to_h do |entry|
        field_id = entry.custom_field_id
        rows = by_field.fetch(field_id, [])
        source_value = if entry.custom_field.multiple?
                         rows.map { |row| row['value'] }
                       else
                         rows.first&.fetch('value')
                       end
        [field_id, changes.fetch(field_id, source_value.nil? ? entry.value : source_value)]
      end
      stage = amanat_item ? :amanat_save_create_item : :amanat_save_create_company
      save_migration_issue!(new_issue, source_id: old_issue.id, stage: stage)
      reconcile_custom_values!(source_rows, new_issue.id, changes)
      new_issue.id
    end

    def move_payment!(id, new_parent_id)
      payment = Issue.find(id)
      original_status_id = payment.status_id
      original_closed_on = payment.closed_on
      payment.parent_issue_id = new_parent_id
      save_migration_issue!(payment, source_id: id, stage: :amanat_save_move_payment)
      # A host callback may change a payment's status when its parent changes.
      # The migration must preserve the payment's original workflow state.
      persisted = Issue.find(id)
      if persisted.status_id.to_i != original_status_id.to_i || persisted.closed_on != original_closed_on
        Issue.where(id: id).update_all(status_id: original_status_id, closed_on: original_closed_on)
      end
    end

    def save_migration_issue!(issue, source_id:, stage:)
      issue.extend(MigrationCommitEffects)
      issue.notify = false
      # Amanat migration performs its own hierarchy and financial calculations.
      # Avoid running project-level My Rules callbacks on these internal saves;
      # normal user saves of the migrated issues still run all selected rules.
      issue.instance_variable_set(:@redmine_my_rules_skip_workflows, true)
      saved = SaveFeedback.allow_save { issue.save! }
      return if saved && issue.errors.empty?

      raise_save_rejection!(issue, source_id, stage)
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved => e
      raise unless e.record.equal?(issue)

      raise_save_rejection!(issue, source_id, stage)
    ensure
      issue.remove_instance_variable(:@redmine_my_rules_skip_workflows) if issue&.instance_variable_defined?(:@redmine_my_rules_skip_workflows)
    end

    def raise_save_rejection!(issue, source_id, stage)
      detail = SaveFeedback.messages(issue).join(' • ')
      detail = I18n.t(:amanat_save_rejected_without_details) if detail.empty?
      raise Error, I18n.t(stage, id: source_id, subject: issue.subject, message: detail)
    end

    def recalculate_migration_parent!(id)
      issue = Issue.find(id)
      issue.instance_variable_set(:@redmine_my_rules_skip_workflows, true)
      saved = SaveFeedback.allow_save { issue.send(:recalculate_attributes_for, issue.parent_id) }
      return if saved

      raise Error, I18n.t(:amanat_save_parent_rejected, id: issue.parent_id)
    ensure
      issue.remove_instance_variable(:@redmine_my_rules_skip_workflows) if issue&.instance_variable_defined?(:@redmine_my_rules_skip_workflows)
    end

    def scheduled_successors(issue_ids)
      successors = raw_rows('issue_relations', 'issue_from_id IN (?) AND relation_type=?', issue_ids, 'precedes')
      successors.map { |row| row.fetch('issue_to_id').to_i }.uniq - issue_ids
    end

    def scheduled_dates(issue_ids)
      return [] if issue_ids.empty?

      Issue.where(id: issue_ids).order(:id).pluck(:id, :start_date, :due_date)
    end

    def verify_original_relations!
      expected = @reversal_before.fetch('relations_original')
      current = @reversal_capture.from_any_relations(@all_original_ids)
      copied_ids = @mapping.values
      original = current.reject { |row| (copied_ids & row.values_at('issue_from_id', 'issue_to_id').map(&:to_i)).any? }
      return if original == expected

      raise Error, 'غيّر Redmine علاقة بين بنود أصلية أثناء نقل الدفعات؛ أُلغيت العملية لحماية الروابط'
    end

    # Attachments are never modified in place by Redmine (a new upload gets a
    # new disk_filename; deleting removes one directory entry). A hard link in
    # the same directory is therefore a real, independent file entry that is
    # instant and uses no extra disk. Falls back to a verified byte copy when
    # the filesystem refuses hard links.
    def copy_attachment_file!(src, target, attachment_id)
      File.link(src, target)
    rescue SystemCallError
      FileUtils.cp(src, target)
      unless Digest::SHA256.file(src).hexdigest == Digest::SHA256.file(target).hexdigest
        raise Error, "لم تتطابق نسخة المرفق ##{attachment_id}"
      end
    end

    def reconcile_custom_values!(source_rows, new_id, changes)
      model_rows = raw_rows('custom_values', 'customized_type=? AND customized_id=?', 'Issue', new_id)
                   .group_by { |row| row.fetch('custom_field_id').to_i }
      source_rows.each do |source|
        field_id = source.fetch('custom_field_id').to_i
        old_cv_id = source.fetch('id').to_i
        wanted = changes.fetch(field_id, source['value'])
        rows = model_rows.fetch(field_id, [])
        index = rows.index { |row| row['value'] == wanted }
        existing = index ? rows.delete_at(index) : rows.shift
        if existing
          update_row!('custom_values', existing.fetch('id'), 'value' => wanted) unless existing['value'] == wanted
          @custom_value_mapping[old_cv_id] = existing.fetch('id')
        else
          row = source.except('id').merge('customized_id' => new_id, 'value' => wanted)
          @custom_value_mapping[old_cv_id] = insert_row!('custom_values', row)
        end
      end
      apply_issue_fields!(new_id, changes)
    end

    def duplicate_all_attachments!
      @attachments.each do |old|
        new_container_id = old.container_type == 'CustomValue' ? @custom_value_mapping[old.container_id] : @mapping[old.container_id]
        next unless new_container_id
        src = old.diskfile
        basename = File.basename(src)
        safe_name = basename.gsub(/[^a-zA-Z0-9_.-]/, '_')
        safe_name = safe_name[-140, 140] if safe_name.length > 140
        new_filename = "#{Time.current.utc.strftime('%y%m%d%H%M%S')}_amanat_#{SecureRandom.hex(12)}_#{safe_name}"
        target = File.join(File.dirname(src), new_filename)
        raise Error, "مسار المرفق الجديد موجود مسبقاً: #{target}" if File.exist?(target)
        @physical_files << target
        copy_attachment_file!(src, target, old.id)
        row = old.attributes.reject { |k, _| k == 'id' }
        row['container_id'] = new_container_id
        row['disk_filename'] = new_filename
        row['created_on'] = Time.current if row.key?('created_on')
        @attachment_mapping[old.id] = insert_row!('attachments', row)
      end
      @file_custom_values.each do |cv|
        next if cv.value.to_s.empty?
        new_attachment_id = @attachment_mapping.fetch(cv.value.to_i)
        update_row!('custom_values', @custom_value_mapping.fetch(cv.id), 'value' => new_attachment_id.to_s)
      end
    end

    def duplicate_watchers!
      return unless conn.data_source_exists?('watchers')
      @mapping.each do |old_id, new_id|
        raw_rows('watchers', 'watchable_type=? AND watchable_id=?', 'Issue', old_id).each do |row|
          row.delete('id')
          row['watchable_id'] = new_id
          insert_row!('watchers', row)
        end
      end
    end

    def relation_count
      ids = [issue_id] + @companies.map(&:id)
      conn.select_value("SELECT COUNT(*) FROM #{qt('issue_relations')} WHERE issue_from_id IN (#{ids.join(',')}) OR issue_to_id IN (#{ids.join(',')})").to_i
    end

    def duplicate_issue_relations!
      ids = @mapping.keys
      rows = conn.select_all("SELECT * FROM #{qt('issue_relations')} WHERE issue_from_id IN (#{ids.join(',')}) OR issue_to_id IN (#{ids.join(',')}) ORDER BY id").to_a
      rows.each do |row|
        row.delete('id')
        row['issue_from_id'] = @mapping.fetch(row['issue_from_id'].to_i, row['issue_from_id'])
        row['issue_to_id'] = @mapping.fetch(row['issue_to_id'].to_i, row['issue_to_id'])
        next if row['issue_from_id'].to_i == row['issue_to_id'].to_i
        # If another relation already connects these endpoints, avoid violating
        # Redmine's unique issue_from_id / issue_to_id index.
        exists = conn.select_value("SELECT COUNT(*) FROM #{qt('issue_relations')} WHERE issue_from_id=#{val(row['issue_from_id'])} AND issue_to_id=#{val(row['issue_to_id'])}").to_i.positive?
        next if exists
        insert_row!('issue_relations', row)
      end
    end

    def duplicate_explicit_links!
      Configuration.extra_links(options).each do |table, column|
        @mapping.each do |old_id, new_id|
          raw_rows(table, "#{qc(column)}=?", old_id).each do |row|
            row.delete('id')
            row[column] = new_id
            insert_row!(table, row)
          end
        end
      end
    end

    def apply_issue_fields!(id, changes)
      field_keys = changes.keys.reject { |k| k == :status_id }.map { |k| Integer(k) }
      existing = if field_keys.empty?
                   {}
                 else
                   raw_rows('custom_values', 'customized_type=? AND customized_id=? AND custom_field_id IN (?)',
                            'Issue', id, field_keys).group_by { |r| r['custom_field_id'].to_i }
                 end
      changes.each do |key, value|
        if key == :status_id
          Issue.where(id: id).update_all(status_id: value, updated_on: Time.current)
          next
        end
        field_id = Integer(key)
        rows = existing[field_id] || []
        raise Error, "الحقل المالي ##{field_id} مكرر في Issue ##{id}" if rows.length > 1
        if rows.empty?
          insert_row!('custom_values', 'customized_type' => 'Issue', 'customized_id' => id,
                                         'custom_field_id' => field_id, 'value' => value.to_s)
        else
          update_row!('custom_values', rows.first.fetch('id'), 'value' => value.to_s)
        end
      end
      Issue.where(id: id).update_all(updated_on: Time.current) if changes.any?
    end

    def moved_payment_ids
      plan.companies.flat_map { |c| c.fetch(:payments).select { |p| plan.move?(p) }.map { |p| p.fetch(:id) } }
    end

    def financial_state_for(ids)
      return [] if ids.empty?
      nodes = Issue.where(id: ids).order(:id).pluck(:id, :status_id)
      custom_fields = (Planner::FIELDS.values + [FieldIds[:savings]]).uniq
      rows = CustomValue.where(customized_type: 'Issue', customized_id: ids,
                               custom_field_id: custom_fields).order(:customized_id, :custom_field_id, :id)
                        .pluck(:customized_id, :custom_field_id, :value)
      [nodes, rows]
    end

    def sibling_proof
      sibling_ids = Issue.where(parent_id: @source.parent_id).where.not(id: issue_id)
                         .where.not(id: (@mapping || {}).values).pluck(:id)
      financial_state_for(sibling_ids)
    end

    def excluded_mixed_proof
      return [] unless plan.scenario == :mixed
      financial_state_for(@excluded_mixed_ids || [])
    end

    def excluded_case_four_proof
      return [] unless plan.scenario == :closed_only
      excluded_ids = @excluded_case_four_ids || []
      financial_state_for(excluded_ids)
    end

    def verify_result!
      verify_fields!(issue_id, plan.item_old)
      verify_fields!(@mapping.fetch(issue_id), plan.item_new)
      plan.companies.each do |company|
        id = company.fetch(:issue).fetch(:id)
        verify_fields!(id, plan.company_old(company))
        verify_fields!(@mapping.fetch(id), plan.company_new(company))
        company.fetch(:payments).each { |payment| verify_fields!(payment.fetch(:id), plan.payment_update(company, payment)) }
      end
      @file_custom_values.each do |cv|
        next if cv.value.to_s.empty?
        new_cv = CustomValue.find(@custom_value_mapping.fetch(cv.id))
        attachment = Attachment.find(@attachment_mapping.fetch(cv.value.to_i))
        unless new_cv.value == attachment.id.to_s && attachment.container_type == 'CustomValue' && attachment.container_id == new_cv.id
          raise Error, "لم يُربط حقل الوثيقة الجديد ##{new_cv.id} بشكل صحيح"
        end
        raise Error, "ملف الوثيقة الجديدة غير موجود" unless File.file?(attachment.diskfile)
      end
      cloned_item = Issue.find(@mapping.fetch(issue_id))
      raise Error, 'تغير مشروع البند الجديد' unless cloned_item.project_id == @source.project_id
      raise Error, 'تغير أب البند الجديد' unless cloned_item.parent_id == @source.parent_id
      raise Error, 'حالة البند الجديد ليست الحالة الأصلية' unless cloned_item.status_id == @source.status_id
      raise Error, 'اسم البند الجديد لا يطابق اسم البند القديم' unless cloned_item.subject == @source.subject
      if @item_transformation[:tracker_id]
        raise Error, 'Tracker بند الأمانات ليس المطلوب' unless cloned_item.tracker_id == @item_transformation[:tracker_id]
      end
      raise Error, 'اسم البند القديم تغيّر' unless Issue.find(issue_id).subject == @source.subject
      expected_custom_values = ItemTransformation.expected_custom_values(@item_transformation)
      expected_custom_values.each do |field_id, value|
        actual = CustomValue.where(customized_type: 'Issue', customized_id: cloned_item.id, custom_field_id: field_id).pluck(:value)
        raise Error, "حقل الأمانات ##{field_id} لم يُحفظ بالشكل الصحيح" unless actual == [value]
      end
      raise Error, 'لم تتغير حالة البند القديم' unless Issue.find(issue_id).status_id == plan.item_old.fetch(:status_id)
      plan.companies.each do |company|
        original_id = company.fetch(:issue).fetch(:id)
        new_co = Issue.find(@mapping.fetch(original_id))
        raise Error, "خطأ في أب الشركة ##{new_co.id}" unless new_co.parent_id == cloned_item.id
        raise Error, "خطأ في مشروع الشركة ##{new_co.id}" unless new_co.project_id == @source.project_id
        raise Error, 'حالة الشركة الجديدة تغيرت' unless new_co.status_id == company.fetch(:issue).fetch(:status_id)
        company.fetch(:payments).each do |pay|
          expected_parent = plan.move?(pay) ? new_co.id : original_id
          raise Error, "الدفعة ##{pay[:id]} مربوطة بأب غير صحيح" unless Issue.find(pay[:id]).parent_id == expected_parent
          if plan.move?(pay)
            raise Error, "حالة الدفعة ##{pay[:id]} تغيرت أثناء النقل" unless Issue.find(pay[:id]).status_id.to_i == pay.fetch(:status_id).to_i
          end
        end
      end
      (@mapping.values + moved_payment_ids).each do |id|
        node = Issue.find(id)
        raise Error, "Nested set غير صالح لـIssue ##{id}" unless node.root_id == root_id && node.lft && node.rgt && node.lft < node.rgt
      end
      @mapping.each do |old_id, new_id|
        old_count = Attachment.where(container_type: 'Issue', container_id: old_id).count
        new_count = Attachment.where(container_type: 'Issue', container_id: new_id).count
        raise Error, "نقص بالمرفقات في Issue ##{new_id}" unless new_count == old_count
      end
    end

    def verify_fields!(id, changes)
      field_keys = changes.keys.reject { |f| f == :status_id }.map { |f| Integer(f) }
      stored = if field_keys.empty?
                 {}
               else
                 CustomValue.where(customized_type: 'Issue', customized_id: id, custom_field_id: field_keys)
                            .order(:id).pluck(:custom_field_id, :value)
                            .each_with_object({}) { |(fid, v), h| (h[fid.to_i] ||= []) << v }
               end
      changes.each do |field, expected|
        actual = if field == :status_id
                   [Issue.find(id).status_id.to_s]
                 else
                   stored.fetch(Integer(field)) { [] }
                 end
        raise Error, "فشل التحقق من الحقل #{field} في البند ##{id}" unless actual == [expected.to_s]
      end
    end

    def record_migration_journals!
      new_item_id = @mapping.fetch(issue_id)
      actor = user.respond_to?(:name) ? user.name.to_s : user.id.to_s
      actor = "##{user.id}" if actor.empty?
      touched_ids = (@all_original_ids + @mapping.values).uniq.sort
      # In case 4, paid/closed payments stay completely untouched: no field
      # update, parent change, or journal entry for an unchanged payment.
      if %i[closed_only mixed].include?(plan.scenario)
        unchanged_payments = plan.companies.flat_map do |company|
          company.fetch(:payments).select { |p| plan.closed?(p) }.map { |p| p.fetch(:id) }
        end
        touched_ids -= unchanged_payments
      end
      touched_ids.each do |id|
        old = @journal_before[id]
        nature = if id == issue_id
                   'البند الأصلي'
                 elsif id == new_item_id
                   'بند الأمانات الجديد'
                 elsif @mapping.key?(id)
                   'الشركة الأصلية'
                 elsif @mapping.value?(id)
                   'الشركة الجديدة'
                 else
                   'الدفعة'
                 end
        JournalWriter.write!(issue_id: id, user: user,
          notes: "ترحيل أمانات: قام #{actor} (##{user.id}) بترحيل البند ##{issue_id} إلى ##{new_item_id} — #{nature}",
          before: old)
      end
    end

    def save_reversal_snapshot!
      original_ids = @all_original_ids
      new_ids = @mapping.values
      affected_ids = (original_ids + new_ids).uniq
      after = @reversal_capture.capture(affected_ids: affected_ids,
                                        new_ids: new_ids, extra: @reversal_extra)
      journals_now = Journal.where(journalized_type: 'Issue', journalized_id: affected_ids).pluck(:id)
      # Include journals that existed BEFORE migration as well as newly
      # created ones. Otherwise reversal mistakes old historical entries for
      # post-migration edits and falsely rejects a clean undo.
      baseline_journals = journals_now
      hashes = after.fetch('attachments_new').to_h do |row|
        attachment = Attachment.find(row.fetch('id'))
        [attachment.id.to_s, Digest::SHA256.file(attachment.diskfile).hexdigest]
      end
      reversal_payload = Reversal.reversal_payload(before: @reversal_before, after: after,
        original_ids: original_ids, new_ids: new_ids, moved_ids: moved_payment_ids,
        extra: @reversal_extra, journal_ids: baseline_journals,
        attachment_hashes: hashes).merge('numbering_field_ids' => @item_transformation.fetch(:required_field_ids),
                                        'ancestor_fields' => @ancestor_fields)
      conn.update("UPDATE #{qt('amanat_migration_runs')} SET reversal_json=#{val(JSON.generate(reversal_payload))} WHERE source_issue_id=#{val(issue_id)} AND new_issue_id=#{val(@mapping.fetch(issue_id))}")
      raise Error, 'لم يتم حفظ نسخة الاسترجاع الخاصة بالترحيل' if conn.select_value("SELECT reversal_json FROM #{qt('amanat_migration_runs')} WHERE source_issue_id=#{val(issue_id)}").to_s.empty?
    end

    def record_financial_snapshot!(migration_run_id)
      field_ids = {
        observed: FieldIds[:budget], referral: FieldIds[:award], paid: FieldIds[:paid],
        unpaid: FieldIds[:unpaid], savings: FieldIds[:savings]
      }
      original_values = @reversal_before.fetch('custom_values', []).select do |row|
        row['customized_type'] == 'Issue' && row['customized_id'].to_i == issue_id.to_i
      end.index_by { |row| row['custom_field_id'].to_i }
      values = field_ids.to_h do |role, field_id|
        row = original_values[field_id.to_i]
        [role.to_s, row && row['value']]
      end
      snapshot = { field_ids: field_ids.transform_values(&:to_i), values: values }
      insert_row!('amanat_migration_financial_snapshots',
        'migration_run_id' => migration_run_id,
        'source_issue_id' => issue_id,
        'new_issue_id' => @mapping.fetch(issue_id),
        'financial_values_json' => JSON.generate(snapshot),
        'created_at' => Time.current, 'updated_at' => Time.current)
    end

    def record_run!(result)
      insert_row!('amanat_migration_runs', 'source_issue_id' => issue_id,
                                           'new_issue_id' => @mapping.fetch(issue_id),
                                           'user_id' => user.id,
                                           'scenario' => plan.scenario.to_s,
                                           'snapshot_digest' => digest,
                                           'report_json' => JSON.pretty_generate(result),
                                           'created_at' => Time.current, 'updated_at' => Time.current)
    end
  end
end
