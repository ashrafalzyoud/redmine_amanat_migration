# frozen_string_literal: true
require 'json'
require 'digest'
require 'fileutils'
require 'securerandom'
require 'set'
require 'time'
require_relative 'field_ids'

module RedmineAmanatMigration
  # Snapshot-assisted reversal; no guessed values or Issue#destroy callbacks.
  # Journal history is NEVER deleted or rewritten during reversal.  A new
  # reversal journal is added to the surviving original Issues instead.
  class Reversal
    MUTABLE_ISSUE_ATTRIBUTES = %w[lft rgt root_id updated_on lock_version].freeze
    attr_reader :run_id, :user

    def initialize(run_id:, user:)
      @run_id = Integer(run_id)
      @user = user
      raise Error, 'التراجع متاح لمسؤول Redmine فقط' unless user.admin?
    end

    def connection = Issue.connection
    def qt(table) = connection.quote_table_name(table)
    def q(value) = connection.quote(value)
    def qc(column) = connection.quote_column_name(column)

    def rows(table, conditions = {}, order: 'id')
      where = conditions.map { |k,v| "#{qc(k)}=#{q(v)}" }.join(' AND ')
      connection.select_all("SELECT * FROM #{qt(table)}#{where.empty? ? '' : ' WHERE ' + where} ORDER BY #{qc(order)}").to_a
    end

    def related(table, column, ids)
      return [] if ids.empty?
      connection.select_all("SELECT * FROM #{qt(table)} WHERE #{qc(column)} IN (#{ids.map { |id| q(id) }.join(',')}) ORDER BY id").to_a
    end

    def from_any_relations(ids)
      return [] if ids.empty?
      values = ids.map { |id| q(id) }.join(',')
      connection.select_all("SELECT * FROM #{qt('issue_relations')} WHERE issue_from_id IN (#{values}) OR issue_to_id IN (#{values}) ORDER BY id").to_a
    end

    # Tracker 184 is outside the payment -> company -> work-item -> tender
    # business tree. Resolve it from the persisted Related issue link first,
    # then fall back to the same My Rules field-key matcher while cloned items
    # are still present. Never treat the work item's parent_id as a position.
    def financial_position_ids_for_reversal(new_ids:, locked_issues:, relation_rows:)
      position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
      new_id_set = new_ids.map(&:to_i).to_set
      linked_ids = relation_rows.filter_map do |relation|
        from_id = relation['issue_from_id'].to_i
        to_id = relation['issue_to_id'].to_i
        next unless new_id_set.include?(from_id) || new_id_set.include?(to_id)

        new_id_set.include?(from_id) ? to_id : from_id
      end
      linked_position_ids = Issue.where(id: linked_ids, tracker_id: position_tracker_id).pluck(:id)

      eligible_tracker_ids = (RedmineMyRules::Configuration.tender_tracker_ids(:settlement) +
                               RedmineMyRules::Configuration.tender_tracker_ids(:trust)).map(&:to_i)
      matched_position_ids = locked_issues.select do |issue|
        new_id_set.include?(issue.id.to_i) && eligible_tracker_ids.include?(issue.tracker_id.to_i)
      end.filter_map do |issue|
        RedmineMyRules::Services::TenderFinancialRefresh.financial_position_for(issue)&.id
      end

      (linked_position_ids + matched_position_ids).map(&:to_i).uniq
    end

    def attachment_rows(new_ids)
      cv_ids = related('custom_values', 'customized_id', new_ids).select { |r| r['customized_type']=='Issue' }.map { |r| r['id'] }
      attachments = related('attachments', 'container_id', new_ids).select { |r| r['container_type']=='Issue' }
      attachments + related('attachments', 'container_id', cv_ids).select { |r| r['container_type']=='CustomValue' }
    end

    def capture(affected_ids:, new_ids:, extra:)
      originals = affected_ids.map(&:to_i) - new_ids.map(&:to_i)
      state = {
        'issues' => related('issues', 'id', affected_ids),
        'custom_values' => related('custom_values', 'customized_id', affected_ids).select { |r| r['customized_type']=='Issue' },
        'attachments_new' => attachment_rows(new_ids),
        'attachments_original' => attachment_rows(originals),
        'watchers_new' => related('watchers', 'watchable_id', new_ids).select { |r| r['watchable_type']=='Issue' },
        'watchers_original' => related('watchers', 'watchable_id', originals).select { |r| r['watchable_type']=='Issue' },
        'relations_new' => from_any_relations(new_ids),
        'relations_original' => from_any_relations(originals),
        'extra_new' => {}, 'extra_original' => {}
      }
      extra.each do |table,column|
        state['extra_new']["#{table}:#{column}"] = related(table, column, new_ids)
        state['extra_original']["#{table}:#{column}"] = related(table, column, originals)
      end
      state
    end

    def stable_json(data) = JSON.parse(JSON.generate(data))

    def normalize_state(state, editable_ids: [], numbering_ids: FieldIds.numbers)
      value = stable_json(state)
      value.fetch('issues').each do |row|
        MUTABLE_ISSUE_ATTRIBUTES.each { |key| row.delete(key) }
      end
      value.fetch('custom_values').reject! do |row|
        editable_ids.include?(row['customized_id'].to_i) && numbering_ids.include?(row['custom_field_id'].to_i)
      end
      value
    end

    def self.reversal_payload(before:, after:, original_ids:, new_ids:, moved_ids:, extra:, journal_ids:, attachment_hashes:)
      {'before' => before, 'after' => after, 'original_ids' => original_ids,
       'new_ids' => new_ids, 'moved_ids' => moved_ids, 'extra' => extra,
       'journal_ids' => journal_ids, 'attachment_hashes' => attachment_hashes}
    end

    ANCESTOR_FIELDS = %w[priority_id start_date due_date done_ratio].freeze

    def self.ancestor_fields(issue)
      ids = issue.ancestors.pluck(:id)
      fields = ANCESTOR_FIELDS & Issue.column_names
      Issue.where(id: ids).order(:id).pluck(:id, *fields).to_h do |id, *values|
        [id.to_s, fields.zip(values).to_h.transform_values { |value| value.is_a?(Date) ? value.iso8601 : value }]
      end
    end

    def self.initial_save_safe?(issue)
      db = Issue.connection
      row = db.select_one("SELECT reversal_json FROM #{db.quote_table_name('amanat_migration_runs')} WHERE new_issue_id=#{db.quote(issue.id)} LIMIT 1")
      return true unless row && row['reversal_json'].present?
      payload = JSON.parse(row.fetch('reversal_json'))
      return true if payload['completed_at'] || !payload.key?('numbering_field_ids')

      helper = allocate
      new_ids = payload.fetch('new_ids').map(&:to_i)
      all_ids = (new_ids + payload.fetch('original_ids').map(&:to_i)).uniq
      current = helper.capture(affected_ids: all_ids, new_ids: new_ids, extra: payload.fetch('extra'))
      return false unless helper.normalize_state(current) == helper.normalize_state(payload.fetch('after'))

      journals = helper.related('journals', 'journalized_id', all_ids)
                       .select { |entry| entry['journalized_type'] == 'Issue' }
      journals.map { |entry| entry['id'].to_i }.sort == payload.fetch('journal_ids').map(&:to_i).sort
    end

    # The user's FIRST normal "Save/تثبيت" on the new issue completes the
    # migration.  It is not an external edit.  Seal a new baseline only after
    # the save AND numbering propagation succeeded in the same transaction.
    # Further saves must never move this baseline.
    def self.seal_after_initial_save!(issue:, user:)
      return false unless issue && issue.persisted?
      db = Issue.connection
      return false unless db.data_source_exists?('amanat_migration_runs')
      sql = "SELECT * FROM #{db.quote_table_name('amanat_migration_runs')} WHERE new_issue_id=#{db.quote(issue.id)} LIMIT 1"
      sql += ' FOR UPDATE' if db.adapter_name.to_s.downcase.match?(/postgres|mysql/)
      run = db.select_one(sql)
      return false unless run && !run['reversal_json'].to_s.empty?
      payload = JSON.parse(run['reversal_json'])
      return false if payload['completed_at']

      # The required fields must really have been saved.  No partial baseline.
      numbering_ids = payload.fetch('numbering_field_ids', FieldIds.numbers)
      numbering_ids.each do |field_id|
        values = CustomValue.where(customized_type: 'Issue', customized_id: issue.id,
          custom_field_id: field_id).pluck(:value)
        raise Error, "لا يمكن اكتمال الترحيل قبل حفظ الحقل ##{field_id}" unless values.size == 1 && !values.first.to_s.strip.empty?
      end
      helper = allocate
      original_ids = payload.fetch('original_ids').map(&:to_i)
      new_ids = payload.fetch('new_ids').map(&:to_i)
      moved_ids = payload.fetch('moved_ids').map(&:to_i)
      ids = (original_ids + new_ids).uniq
      current = helper.capture(affected_ids: ids, new_ids: new_ids, extra: payload.fetch('extra'))
      saved = payload.fetch('after')
      journals = helper.related('journals', 'journalized_id', ids)
                       .select { |row| row['journalized_type'] == 'Issue' }
      safe = if payload.key?('numbering_field_ids')
               comparison = current.dup
               if user.pref.auto_watch_on?('issue_contributed_to')
                 prior_watchers = saved.fetch('watchers_new')
                 added = current.fetch('watchers_new') - prior_watchers
                 if added.one? && added.first.values_at('watchable_id', 'user_id').map(&:to_i) == [issue.id, user.id]
                   comparison['watchers_new'] = current.fetch('watchers_new') - added
                 end
               end
               editable = (new_ids + moved_ids).uniq
               helper.normalize_state(saved, editable_ids: editable, numbering_ids: numbering_ids) ==
                 helper.normalize_state(comparison, editable_ids: editable, numbering_ids: numbering_ids) &&
                 helper.numbering_only_journals?(journals, payload.fetch('journal_ids'), editable, numbering_ids)
             else
               helper.safe_initial_completion?(saved, current, original_ids: original_ids,
                                                new_ids: new_ids, moved_ids: moved_ids)
             end
      unless safe
        # Never certify unseen changes to originals, files, links or structure.
        # The user can still save normally, but reversal stays protected.
        Rails.logger.warn("[amanat_migration] reversal baseline not sealed for run=#{run['id']}: non-initial changes detected") if defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger
        return false
      end
      allowed = (new_ids + moved_ids).uniq
      descendants = Issue.where(parent_id: new_ids).pluck(:id)
      return false unless (descendants - allowed).empty?
      payload['after'] = current
      payload['journal_ids'] = (payload.fetch('journal_ids').map(&:to_i) + journals.map { |row| row['id'].to_i }).uniq.sort
      payload['completed_at'] = Time.current.iso8601
      payload['completed_by_user_id'] = user.id
      payload['sealed_version'] = 1
      db.execute("UPDATE #{db.quote_table_name('amanat_migration_runs')} SET reversal_json=#{db.quote(JSON.generate(payload))} WHERE id=#{db.quote(run['id'])}")
      true
    end

    # During the first Save, changes to newly created Issues are harmless for
    # reversal (those copies are removed). Never accept mutations to original
    # financial fields, existing attachments, link records, or hierarchy.
    def safe_initial_completion?(saved, current, original_ids:, new_ids:, moved_ids:)
      before = normalize_state(saved, editable_ids: moved_ids)
      after = normalize_state(current, editable_ids: moved_ids)
      originals = original_ids.map(&:to_i)
      %w[attachments_new attachments_original watchers_new watchers_original relations_new relations_original extra_new extra_original].each do |key|
        return false unless before.fetch(key) == after.fetch(key)
      end
      %w[issues custom_values].each do |key|
        a = before.fetch(key).select { |r| originals.include?((key == 'issues' ? r['id'] : r['customized_id']).to_i) }
        b = after.fetch(key).select { |r| originals.include?((key == 'issues' ? r['id'] : r['customized_id']).to_i) }
        return false unless a == b
      end
      saved_new_issues = before.fetch('issues').select { |r| new_ids.include?(r['id'].to_i) }
      current_new_issues = after.fetch('issues').select { |r| new_ids.include?(r['id'].to_i) }
      return false unless saved_new_issues.map { |x| x['id'] } == current_new_issues.map { |x| x['id'] }
      saved_new_issues.zip(current_new_issues).all? do |old_row, new_row|
        %w[parent_id project_id root_id].all? { |column| old_row[column] == new_row[column] }
      end
    end

    def numbering_only_journals?(journals, baseline, editable_ids, numbering_ids)
      known_ids = baseline.map(&:to_i)
      later = journals.reject { |row| known_ids.include?(row['id'].to_i) }
      details = related('journal_details', 'journal_id', later.map { |row| row['id'] }).group_by { |row| row['journal_id'] }
      later.all? do |row|
        changes = details.fetch(row['id'], [])
        notes = row['notes'].to_s.strip
        editable_ids.include?(row['journalized_id'].to_i) &&
          (notes.empty? || notes.start_with?('توريث أرقام')) &&
          changes.any? && changes.all? do |change|
            change['property'] == 'cf' && numbering_ids.include?(change['prop_key'].to_i)
          end
      end
    end

    def run!
      raise Error, 'يجب تشغيل التراجع خارج أي معاملة قاعدة بيانات قائمة' if connection.transaction_open?
      files_to_remove = []
      result = nil
      pending = connection.select_one("SELECT source_issue_id, new_issue_id FROM #{qt('amanat_migration_runs')} WHERE id=#{q(run_id)}")
      raise Error, 'سجل الترحيل غير موجود أو سبق التراجع عنه' unless pending
      root = Issue.find(pending.fetch('source_issue_id')).root_id
      Issue.transaction do
        raise Error, 'جذر شجرة الترحيل غير موجود' unless Issue.where(id: root).lock(true).first
        # The normal Save locks the new item before sealing the run row.
        Issue.where(id: pending.fetch('new_issue_id')).lock(true).load
        run = connection.select_one("SELECT * FROM #{qt('amanat_migration_runs')} WHERE id=#{q(run_id)} FOR UPDATE") if connection.adapter_name.downcase.match?(/postgres|mysql/)
        run ||= connection.select_one("SELECT * FROM #{qt('amanat_migration_runs')} WHERE id=#{q(run_id)}")
        raise Error, 'سجل الترحيل غير موجود أو سبق التراجع عنه' unless run
        raise Error, 'هذه العملية قديمة ولا تملك نسخة استرجاع معتمدة؛ لا يمكن التراجع عنها بأمان' if run['reversal_json'].to_s.empty?
        payload = JSON.parse(run.fetch('reversal_json'))
        ids = payload.fetch('original_ids').map(&:to_i)
        new_ids = payload.fetch('new_ids').map(&:to_i)
        moved = payload.fetch('moved_ids').map(&:to_i)
        all_ids = (ids + new_ids).uniq
        raise Error, 'خريطة التراجع غير سليمة' if ids.empty? || new_ids.empty? || ids.include?(run['new_issue_id'].to_i)
        locked = Issue.where(id: all_ids).order(:id).lock(true).to_a
        raise Error, 'أحد السجلات الأصلية أو الجديدة مفقود' unless locked.length == all_ids.length
        raise Error, 'تغير جذر أحد سجلات الترحيل' unless locked.all? { |issue| issue.root_id == root }
        CustomValue.where(customized_type: 'Issue', customized_id: all_ids).order(:id).lock(true).load
        ancestor_fields = payload['ancestor_fields']
        if ancestor_fields && self.class.ancestor_fields(Issue.find(run.fetch('source_issue_id'))) != ancestor_fields.fetch('after')
          raise Error, 'تغيرت تواريخ أو أولويات أو نسب إنجاز البنود الأعلى بعد الترحيل'
        end
        extra = payload.fetch('extra')
        stored = payload.fetch('after')
        current = capture(affected_ids: all_ids, new_ids: new_ids, extra: extra)
        financial_position_ids = financial_position_ids_for_reversal(
          new_ids: new_ids, locked_issues: locked, relation_rows: current.fetch('relations_new')
        )
        strict_snapshot = payload.key?('numbering_field_ids')
        if payload['completed_at'] || strict_snapshot
          # Compare against the actual end of the migration workflow (first
          # successful Save), not the moment copies were first created.
          # NO numbering exemption after this point: later edits are real edits.
          comparable_current = normalize_state(current)
          comparable_stored = normalize_state(stored)
        else
          # Legacy snapshots (0.11.1–0.11.3) lack a completion boundary.
          # Preserve their old, conservative check; never infer a safe undo
          # from changed financial data or unknown custom fields.
          editable = (new_ids + moved).uniq
          comparable_current = normalize_state(current, editable_ids: editable)
          comparable_stored = normalize_state(stored, editable_ids: editable)
        end
        identical = comparable_current == comparable_stored
        # Old 0.11.1–0.11.3 runs captured the new-item snapshot BEFORE the
        # mandatory first Save.  For those only, recognize the legitimate
        # completion if originals and all protected attachments/links are
        # still intact.  Every post-migration Journal must also show ONLY
        # the first numbering save (checked below). Never apply this fallback
        # to the newly sealed runs.
        legitimate_legacy_completion = !strict_snapshot && !payload['completed_at'] &&
          safe_initial_completion?(stored, current, original_ids: ids,
                                   new_ids: new_ids, moved_ids: moved)
        unless identical || legitimate_legacy_completion
          raise Error, 'تم تعديل أحد البنود أو الشركات أو الملفات أو الروابط بعد الترحيل؛ التراجع موقوف لحماية التغييرات اللاحقة'
        end
        # Refuse if someone created new descendants of the cloned subtree.
        allowed_descendants = (new_ids + moved)
        descendants = Issue.where(parent_id: new_ids).pluck(:id)
        raise Error, 'أضيفت دفعة أو شركة جديدة بعد الترحيل؛ التراجع موقوف' unless (descendants - allowed_descendants).empty?
        if connection.data_source_exists?('time_entries') && related('time_entries', 'issue_id', new_ids).any?
          raise Error, 'يوجد ساعات عمل مسجلة على بنود جديدة؛ التراجع موقوف'
        end
        post_journals = related('journals', 'journalized_id', all_ids).select { |r| r['journalized_type']=='Issue' }
        known_journal_ids = payload.fetch('journal_ids').map(&:to_i)
        # 0.11.1–0.11.3 stored only migration-created journals, not the
        # pre-existing Redmine history of the old issue. Recover older entries
        # conservatively by BOTH monotonically earlier ID AND creation time.
        # Newly created runs store the whole known history directly.
        oldest_recorded = known_journal_ids.min
        legacy_existing_ids = if !payload['completed_at'] && oldest_recorded && run['created_at']
          post_journals.select do |j|
            j['id'].to_i < oldest_recorded && j['created_on'] &&
              Time.parse(j['created_on'].to_s) <= Time.parse(run['created_at'].to_s)
          end.map { |j| j['id'].to_i }
        else
          []
        end
        previously_known = (known_journal_ids + legacy_existing_ids).uniq
        later = post_journals.reject { |j| previously_known.include?(j['id'].to_i) }
        if !payload['completed_at'] && later.group_by { |j| j['journalized_id'].to_i }.values.any? { |entries| entries.length > 1 }
          raise Error, 'وجدت عدة حركات حفظ بعد الترحيل على السجل نفسه؛ لا يمكن اعتبارها الحفظ الأول فقط'
        end
        later.each do |journal|
          if payload['completed_at'] || strict_snapshot
            raise Error, "الجورنال ##{journal['id']} سجل تعديلاً بعد اكتمال الترحيل؛ التراجع موقوف"
          end
          # Legacy runs: allow only the three first-Save numbering updates,
          # never unrelated notes or financial/structural changes.
          details = related('journal_details', 'journal_id', [journal['id']])
          accepted = details.any? && details.all? do |detail|
            detail['property'].to_s == 'cf' && FieldIds.numbers.include?(detail['prop_key'].to_i)
          end
          accepted &&= (journal['notes'].to_s.strip.empty? || journal['notes'].to_s.start_with?('توريث أرقام'))
          raise Error, "الجورنال ##{journal['id']} يحتوي تعديلاً لاحقاً غير الترقيم؛ لا يجوز التراجع" unless accepted
        end
        # Keep files readable until the DB commit removes their references.
        attachment_hashes = payload.fetch('attachment_hashes')
        stored.fetch('attachments_new').each do |att|
          actual = Attachment.find(att['id'])
          path = actual.diskfile
          expected = attachment_hashes.fetch(att['id'].to_s)
          raise Error, "الملف المنسوخ ##{att['id']} غير موجود أو متغير" unless File.file?(path) && Digest::SHA256.file(path).hexdigest == expected
          files_to_remove << path
        end
        # Never modify/delete historic journal entries, including the notes
        # from the original migration and the first Save.  Journal records of
        # deleted copies remain retained as audit evidence in the database.
        before_restore_journals = ids.to_h { |id| [id, JournalWriter.snapshot(id)] }
        remove_rows!('issue_relations', current.fetch('relations_new').map { |x| x.fetch('id') })
        remove_rows!('watchers', current.fetch('watchers_new').map { |x| x.fetch('id') })
        current.fetch('extra_new').each do |name, data|
          table, = name.split(':', 2)
          remove_rows!(table, data.map { |x| x.fetch('id') })
        end
        remove_rows!('attachments', current.fetch('attachments_new').map { |x| x.fetch('id') })
        remove_rows!('custom_values', current.fetch('custom_values').select { |row| new_ids.include?(row['customized_id'].to_i) }.map { |r| r.fetch('id') })
        remove_rows!('issues', new_ids.reverse)
        before = payload.fetch('before')
        current_issues = current.fetch('issues').to_h { |row| [row.fetch('id'), row] }
        before.fetch('issues').each do |row|
          # The migration only changes these Issue attributes on originals.
          # Leave creation timestamps and other untouched attributes in their native database types.
          restore_fields = %w[parent_id status_id] + ANCESTOR_FIELDS + %w[closed_on]
          attrs = row.slice(*restore_fields)
          latest = current_issues.fetch(row.fetch('id'))
          attrs['lock_version'] = latest.fetch('lock_version').to_i + 1 if latest.key?('lock_version')
          attrs['updated_on'] = Time.current if latest.key?('updated_on')
          # Parse stored timestamps before passing them back to MySQL.
          if attrs.key?('closed_on') && stable_json(latest['closed_on']) == attrs['closed_on']
            attrs.delete('closed_on')
          elsif attrs['closed_on'].is_a?(String)
            attrs['closed_on'] = Time.parse(attrs['closed_on'])
          end
          update_by_id!('issues', row.fetch('id'), attrs)
        end
        original_current = current.fetch('custom_values').select { |row| ids.include?(row['customized_id'].to_i) }
        remove_rows!('custom_values', original_current.map { |row| row.fetch('id') })
        before.fetch('custom_values').each { |row| insert_explicit!('custom_values', row) }
        if ancestor_fields
          ancestor_fields.fetch('before').each do |id, attrs|
            next if attrs == ancestor_fields.fetch('after')[id]
            Issue.where(id: id).update_all(attrs.merge('updated_on' => Time.current))
          end
        end
        Issue.rebuild_single_tree!(root)
        raise Error, 'فشل إرجاع الأبناء والبنود الأصلية' unless Issue.where(id: ids).count == ids.length
        original_now = capture(affected_ids: ids, new_ids: [], extra: extra)
        expected_before = before.dup
        unless normalize_state(original_now) == normalize_state(expected_before)
          raise Error, 'فشل التحقق من رجوع القيم الأصلية بعد التراجع'
        end
        # A new append-only Journal on EVERY restored original Issue that
        # actually changed.  Keep ALL prior Redmine Journal rows untouched.
        actor = user.respond_to?(:name) ? user.name.to_s : ''
        actor = "##{user.id}" if actor.empty?
        ids.each do |original_id|
          now_snapshot = JournalWriter.snapshot(original_id)
          previous = before_restore_journals.fetch(original_id)
          next if original_id != run['source_issue_id'].to_i && now_snapshot == previous
          JournalWriter.write!(issue_id: original_id, user: user,
            notes: "تم التراجع عن ترحيل الأمانات ##{run_id} بواسطة #{actor} (##{user.id})؛ استُعيد السجل الأصلي وأُلغيت النسخ الجديدة",
            before: previous)
        end
        report = run.fetch('report_json')
        connection.execute("INSERT INTO #{qt('amanat_migration_reversals')} (original_run_id,source_issue_id,new_issue_id,migration_user_id,reversed_by_user_id,scenario,report_json,reversed_at) VALUES (#{[run['id'],run['source_issue_id'],run['new_issue_id'],run['user_id'],user.id,run['scenario'],report,Time.current].map { |v| q(v) }.join(',')})")
        remove_rows!('amanat_migration_runs', [run_id])
        result = {'run_id' => run_id, 'source_issue_id' => run['source_issue_id'],
                  'new_issue_id' => run['new_issue_id'], 'financial_position_ids' => financial_position_ids}
      end
      RunIndex.invalidate!
      result['financial_refresh'] = PostMigrationRefresh.call(
        issue_ids: [result['source_issue_id']],
        financial_position_ids: result['financial_position_ids'], operation: 'reversal'
      )
      files_to_remove.each do |path|
        File.unlink(path)
      rescue Errno::ENOENT
        next
      rescue SystemCallError => e
        Rails.logger.warn("[amanat_migration] reversal #{run_id}: attachment cleanup failed: #{e.class}") if defined?(Rails)
      end
      result
    end

    def remove_where!(table, column, ids)
      return if ids.empty?
      connection.execute("DELETE FROM #{qt(table)} WHERE #{qc(column)} IN (#{ids.map { |id| q(id) }.join(',')})")
    end

    def remove_rows!(table, ids) = remove_where!(table, 'id', ids)

    def update_by_id!(table, id, attrs)
      return if attrs.empty?
      sql = attrs.map { |key, value| "#{qc(key)}=#{q(value)}" }.join(',')
      connection.execute("UPDATE #{qt(table)} SET #{sql} WHERE id=#{q(id)}")
    end

    def insert_explicit!(table, attrs)
      columns = attrs.keys.map { |key| qc(key) }.join(',')
      values = attrs.values.map { |value| q(value) }.join(',')
      connection.execute("INSERT INTO #{qt(table)} (#{columns}) VALUES (#{values})")
    end
  end
end
