# Isolated MySQL integration harness. It uses the Redmine test DB connection,
# but all fixture tables are connection-local TEMPORARY TABLEs. No persistent
# Redmine table is created, cleared, or modified by this test.
require 'minitest/autorun'
require 'logger'
require 'active_record'
require 'json'
require 'tmpdir'
require_relative '../../lib/redmine_amanat_migration/field_ids'
require_relative '../../lib/redmine_amanat_migration/run_index'
require_relative '../../lib/redmine_amanat_migration/numbering_inheritance'
require_relative '../../lib/redmine_amanat_migration/configuration'
require_relative '../../lib/redmine_amanat_migration/planner'
require_relative '../../lib/redmine_amanat_migration/item_transformation'
require_relative '../../lib/redmine_amanat_migration/engine'
require_relative '../../lib/redmine_amanat_migration/journal_writer'
require_relative '../../lib/redmine_amanat_migration/issue_patch'

# This harness runs without Redmine, so it stubs the parts of the integrated
# My Rules plugin that Engine#execute! reaches after the engine itself:
# the workflow-suppression wrapper, and the post-commit financial refresh
# (covered separately by amanat_unified_integration_test.rb).
module RedmineMyRules
  def self.with_workflows_suppressed = yield
end unless defined?(RedmineMyRules) && RedmineMyRules.respond_to?(:with_workflows_suppressed)

module RedmineAmanatMigration
  module PostMigrationRefresh
    def self.call(**arguments) = { status: :stubbed, **arguments }
  end
end unless defined?(RedmineAmanatMigration::PostMigrationRefresh)

HARNESS_TABLES = %w[
  issues custom_values attachments issue_relations watchers purchase_links
  journals journal_details amanat_migration_runs amanat_migration_reversals
  amanat_migration_financial_snapshots
].freeze

def install_mysql_test_tables!
  raise 'Set RAILS_ENV=test before running this database test' unless ENV['RAILS_ENV'] == 'test'

  config_file = ENV['AMANAT_TEST_DB_CONFIG_FILE'].to_s
  raise 'The Rake task must supply the active Rails test DB config' if config_file.empty? || !File.file?(config_file)

  config = JSON.parse(File.read(config_file)).transform_keys(&:to_s)
  adapter = config['adapter'].to_s
  database = config['database'].to_s
  unless adapter == 'mysql2' && database.end_with?('_test')
    raise "Refusing DB test: expected MySQL2 *_test config, got adapter=#{adapter.inspect} database=#{database.inspect}"
  end

  ActiveRecord::Base.establish_connection(config)
  connection = ActiveRecord::Base.connection
  actual_database = connection.select_value('SELECT DATABASE()').to_s
  unless connection.adapter_name.casecmp('Mysql2').zero? && actual_database == database && actual_database.end_with?('_test')
    raise "Refusing DB test: connected to adapter=#{connection.adapter_name.inspect} database=#{actual_database.inspect}"
  end

  # MySQL TEMPORARY TABLEs shadow permanent tables with the same names on this
  # connection and disappear automatically when the test process exits.
  [
    'CREATE TEMPORARY TABLE issues (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, parent_id BIGINT, root_id BIGINT, lft BIGINT, rgt BIGINT, project_id BIGINT, status_id BIGINT, tracker_id BIGINT, subject VARCHAR(255), created_on DATETIME, updated_on DATETIME, closed_on DATETIME) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE custom_values (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, customized_type VARCHAR(255), customized_id BIGINT, custom_field_id BIGINT, `value` LONGTEXT) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE attachments (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, container_type VARCHAR(255), container_id BIGINT, disk_filename VARCHAR(255), filename VARCHAR(255), digest VARCHAR(255), created_on DATETIME) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE issue_relations (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, issue_from_id BIGINT, issue_to_id BIGINT, relation_type VARCHAR(255)) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE watchers (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, watchable_type VARCHAR(255), watchable_id BIGINT, user_id BIGINT) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE purchase_links (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, issue_id BIGINT, purchase_id BIGINT) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE journals (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, journalized_type VARCHAR(255), journalized_id BIGINT, user_id BIGINT, notes LONGTEXT, created_on DATETIME) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE journal_details (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, journal_id BIGINT, property VARCHAR(255), prop_key VARCHAR(255), old_value LONGTEXT, `value` LONGTEXT) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE amanat_migration_runs (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, source_issue_id BIGINT, new_issue_id BIGINT, user_id BIGINT, scenario VARCHAR(255), snapshot_digest VARCHAR(255), report_json LONGTEXT, reversal_json LONGTEXT, created_at DATETIME, updated_at DATETIME, UNIQUE KEY index_harness_run_source (source_issue_id)) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE amanat_migration_reversals (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, original_run_id BIGINT, source_issue_id BIGINT, new_issue_id BIGINT, migration_user_id BIGINT, reversed_by_user_id BIGINT, scenario VARCHAR(255), report_json LONGTEXT, reversed_at DATETIME) ENGINE=InnoDB',
    'CREATE TEMPORARY TABLE amanat_migration_financial_snapshots (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, migration_run_id BIGINT, source_issue_id BIGINT, new_issue_id BIGINT, financial_values_json LONGTEXT, created_at DATETIME, updated_at DATETIME) ENGINE=InnoDB'
  ].each { |sql| connection.execute(sql) }

  # MySQL's metadata APIs may omit TEMPORARY TABLEs from SHOW TABLES. Tell
  # this isolated harness that its known temporary tables are present; all
  # column metadata and SQL still resolve against the temporary tables.
  original_exists = connection.method(:data_source_exists?)
  connection.define_singleton_method(:data_source_exists?) do |table_name|
    HARNESS_TABLES.include?(table_name.to_s) || original_exists.call(table_name)
  end

  # information_schema does not list TEMPORARY tables either, so the primary key
  # lookup used by verify_extra_tables! would return nothing for them.
  original_primary_key = connection.method(:primary_key)
  connection.define_singleton_method(:primary_key) do |table_name|
    HARNESS_TABLES.include?(table_name.to_s) ? 'id' : original_primary_key.call(table_name)
  end
end

install_mysql_test_tables!
class Issue < ActiveRecord::Base
  attr_accessor :notify
  attr_writer :custom_field_values

  def custom_field_values = []
  def recalculate_attributes_for(*) = true
  def parent_issue_id=(id)
    self.parent_id = id
  end

  def ancestors
    ids = []
    node = self
    while node.parent_id
      node = Issue.find(node.parent_id)
      ids << node.id
    end
    Issue.where(id: ids)
  end

  before_create { self.root_id = Issue.find(parent_id).root_id if parent_id }
  after_save { self.class.rebuild_single_tree!(root_id) if root_id }
  def self.rebuild_single_tree!(root)
    index = 0
    walk = lambda do |id|
      left = (index += 1)
      where(parent_id: id).order(:id).pluck(:id).each { |child| walk.call(child) }
      where(id: id).update_all(root_id: root, lft: left, rgt: (index += 1))
    end
    walk.call(root)
  end
end
class Journal < ActiveRecord::Base; end
class CustomValue < ActiveRecord::Base
  before_save { raise 'Unexpected CustomValue callback' }
end
class Attachment < ActiveRecord::Base
  class_attribute :storage
  before_save { raise 'Unexpected Attachment callback' }
  def diskfile = File.join(self.class.storage, disk_filename)
end
class IssueCustomField
  def self.where(*) = self
  def self.pluck(*) = [700]
end
# Redmine model absent from this harness; names only decorate the report.
class IssueStatus
  def self.where(*) = self
  def self.pluck(*) = []
end
class HarnessEngine < RedmineAmanatMigration::Engine
  # The harness supplies source discovery; production prepare! runs on Redmine.
  def prepare!
    @financial_rules = options.fetch('item_financial_rules', {})
    @source = Issue.find(issue_id)
    @budget_line = { id: 0, tracker_id: 0 }
    @annual_reserve_id = nil
    @root_id = @source.root_id
    @companies = Issue.where(parent_id: issue_id).order(:id).to_a
    @payments_by_company = @companies.to_h { |c| [c.id, Issue.where(parent_id: c.id).order(:id).to_a] }
    @all_original_ids = [issue_id] + @companies.map(&:id) + @payments_by_company.values.flatten.map(&:id)
    @issue_snapshots = @all_original_ids.to_h { |id| [id, {id: id, status_id: Issue.find(id).status_id, cf: financial_values(raw_rows('custom_values', 'customized_type=? AND customized_id=?', 'Issue', id), id)}] }
    companies = @companies.map { |c| {issue: @issue_snapshots[c.id], payments: @payments_by_company[c.id].map { |p| @issue_snapshots[p.id] }} }
    @plan = RedmineAmanatMigration::Planner.new(item: @issue_snapshots[issue_id], companies: companies, closed_ids: [8],
      options: {item_migrated_status_id: 90, company_migrated_status_id: 91, company_fully_paid_status_id: 92, savings_field_id: 295, item_financial_rules: @financial_rules})
    if @plan.scenario == :closed_only
      kept = @plan.case_four_companies
      raise RedmineAmanatMigration::Error, 'لا يوجد شركات للترحيل' if kept.empty?
      keep_ids = kept.map { |c| c[:issue][:id] }
      @excluded_case_four_ids = @companies.reject { |co| keep_ids.include?(co.id) }.flat_map { |co| [co.id] + @payments_by_company.fetch(co.id).map(&:id) }
      @companies.select! { |co| keep_ids.include?(co.id) }
      @payments_by_company.select! { |cid, _| keep_ids.include?(cid) }
      @all_original_ids = [issue_id] + @companies.map(&:id) + @payments_by_company.values.flatten.map(&:id)
      @plan = RedmineAmanatMigration::Planner.new(item: @issue_snapshots[issue_id], companies: kept, closed_ids: [8], options: @plan.options, scenario: :closed_only)
    end
    numbering = @plan.scenario == :companies_only ? [536, 537, 418] : [502, 503, 504]
    @item_transformation = {subject: @source.subject, tracker_id: 4, custom_values: {539 => '7'},
                            numbering_values: {},
                            manual_fields_to_clear: [501] + numbering, required_field_ids: numbering}
    ensure_files_present!(@all_original_ids)
    verify_database_safety!
    verify_extra_tables!
    @relation_count = relation_count
    loaded = Issue.where(id: @all_original_ids).index_by(&:id)
    values = raw_rows('custom_values', 'customized_type=? AND customized_id IN (?)', 'Issue', @all_original_ids)
    @digest = snapshot_digest(loaded, values.group_by { |row| row.fetch('customized_id').to_i })
    self
  end
end
class EngineDatabaseTest < Minitest::Test
  def setup
    HARNESS_TABLES.each { |table| ActiveRecord::Base.connection.execute("DELETE FROM `#{table}`") }
    @dir = Dir.mktmpdir('amanat-test')
    Attachment.storage = @dir
    @options = {'copy_watchers' => '1', 'extra_issue_link_tables' => 'purchase_links:issue_id'}
    @user = Struct.new(:id).new(1)
    @root = node(nil, 1)
    @item = node(@root, 2)
  end
  def teardown = FileUtils.remove_entry(@dir)
  def node(parent, status)
    now = Time.now
    Issue.insert_all!([{parent_id: parent, project_id: 1, status_id: status, tracker_id: 2, subject: 'اسم أصلي', created_on: now, updated_on: now}])
    id = Issue.maximum(:id)
    Issue.where(id: id).update_all(root_id: @root || id)
    {68 => '100', 294 => '80', 292 => '20', 293 => '60', 239 => '30', 600 => '17', 295 => '5'}.each { |f,v| cf(id,f,v) }
    id
  end
  def cf(issue, field, value)
    CustomValue.insert_all!([{customized_type: 'Issue', customized_id: issue, custom_field_id: field, value: value}])
    CustomValue.maximum(:id)
  end
  def file(container_type, container_id, name)
    File.binwrite(File.join(@dir,name), "binary\x00 #{name}")
    Attachment.insert_all!([{container_type: container_type, container_id: container_id, disk_filename: name, filename: name}])
    Attachment.maximum(:id)
  end
  def fields(id) = CustomValue.where(customized_type: 'Issue', customized_id: id).pluck(:custom_field_id,:value).to_h
  def engine(klass = HarnessEngine) = klass.new(issue_id: @item, user: @user, options: @options)
  def seed_documents(id)
    normal = file('Issue',id,"normal-#{id}.pdf")
    cv = cf(id,700,'')
    doc = file('CustomValue',cv,"document-#{id}.pdf")
    CustomValue.where(id: cv).update_all(value: doc.to_s)
    [normal,cv,doc]
  end
  def test_all_five_cases_copy_files_and_values_and_preserve_payment_identity
    scenarios = [:no_company, :companies_only, :open_only, :closed_only, :mixed]
    scenarios.each_with_index do |scenario, index|
      @item = node(@root,2) if index > 0
      company = node(@item,3) unless scenario == :no_company
      payments = []
      payments << node(company,5) if [:open_only,:mixed].include?(scenario)
      payments << node(company,8) if [:closed_only,:mixed].include?(scenario)
      docs = seed_documents(@item)
      seed_documents(company) if company
      Issue.rebuild_single_tree!(@root)
      result = engine.execute_direct!
      assert_equal scenario.to_s, result[:scenario_key]
      new_id = result[:new_issue_id]
      assert_equal @root, Issue.find(new_id).parent_id
      assert_equal 2, Issue.find(new_id).status_id
      assert_equal 90, Issue.find(@item).status_id
      assert_equal '0', fields(@item)[293] if scenario == :no_company
      assert_equal '0', fields(@item)[68] if scenario == :no_company
      if scenario == :open_only
        assert_equal '0', fields(@item)[239], 'case three original raised-for-payment must be zero'
      end
      if scenario == :companies_only
        assert_equal '0', fields(@item)[68]
        assert_equal '0', fields(@item)[294]
        assert_equal '0', fields(@item)[293]
        assert_equal '0', fields(@item)[295]
        assert_equal '80', fields(new_id)[68]
        assert_equal '0', fields(new_id)[293]
        assert_equal '0', fields(new_id)[295]
        assert_equal '0', fields(company)[293]
        assert_equal '0', fields(company)[294]
        assert_equal '60', fields(result[:mapping][company])[293]
        assert_equal '80', fields(result[:mapping][company])[294]
      end
      cv = CustomValue.find_by!(customized_type: 'Issue', customized_id: new_id, custom_field_id: 700)
      attachment = Attachment.find(cv.value)
      assert_equal 'CustomValue', attachment.container_type
      assert_equal cv.id, attachment.container_id
      refute_equal docs[2], attachment.id
      assert_equal docs[1], Attachment.find(docs[2]).container_id
      assert_equal File.binread(Attachment.find(docs[2]).diskfile), File.binread(attachment.diskfile)
      # Copy is an instant hard link: independent directory entry, same bytes.
      refute_equal Attachment.find(docs[2]).diskfile, attachment.diskfile
      assert_equal File.stat(Attachment.find(docs[2]).diskfile).ino, File.stat(attachment.diskfile).ino
      # Redmine AttachmentFormat's ownership check accepts this new field.
      assert_equal new_id, CustomValue.find(attachment.container_id).customized_id
      payments.each do |id|
        pay = Issue.find(id)
        assert_equal(pay.status_id == 8 ? company : result[:mapping][company], pay.parent_id)
      end
      assert_equal 1, ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM amanat_migration_runs WHERE source_issue_id=#{@item}")
      # One Redmine-visible migration journal per issue the operation touched.
      unchanged_closed = [:closed_only,:mixed].include?(scenario) ? payments.select { |pid| Issue.find(pid).status_id == 8 } : []
      touched = (result[:mapping].keys + result[:mapping].values + (payments - unchanged_closed)).uniq
      touched.each do |id|
        journals = ActiveRecord::Base.connection.select_all("SELECT * FROM journals WHERE journalized_id=#{id} AND journalized_type='Issue'")
        assert_equal 1, journals.length
        assert_includes journals.first['notes'], 'ترحيل أمانات'
        assert_equal @user.id, journals.first['user_id']
      end
      company = nil
    end
  end
  def test_case_four_preserves_paid_and_zeros_savings_preserves_closed_payments_and_journals
    first_company = node(@item, 3)
    first_payment = node(first_company, 8)
    second_company = node(@item, 3)
    second_payment = node(second_company, 8)
    # Use distinct original paid amounts; each closed payment must copy its
    # own OLD company's unchanged #292, never another company's amount.
    CustomValue.where(customized_type: 'Issue', customized_id: first_company, custom_field_id: 292).update_all(value: '73.25')
    CustomValue.where(customized_type: 'Issue', customized_id: second_company, custom_field_id: 292).update_all(value: '11.50')
    Issue.rebuild_single_tree!(@root)
    result = engine.execute_direct!
    assert_equal 'closed_only', result[:scenario_key]
    new_item_id = result[:new_issue_id]
    assert_equal '0', fields(@item)[295], 'old item savings #295 must be zero only in case 4'
    assert_equal '120', fields(new_item_id)[68]
    assert_equal '120', fields(new_item_id)[294]
    assert_equal '0', fields(new_item_id)[239]
    assert_equal '0', fields(new_item_id)[292]
    assert_equal '0', fields(new_item_id)[295]
    {first_company => ['73.25', first_payment], second_company => ['11.5', second_payment]}.each do |company_id, (expected_paid, payment_id)|
      new_company = result[:mapping].fetch(company_id)
      assert_equal 91, Issue.find(company_id).status_id
      assert_equal expected_paid, BigDecimal(fields(company_id)[292]).to_s('F').sub(/\.0+\z/, ''), 'old company #292 must remain unchanged'
      assert_equal '0', fields(company_id)[293]
      assert_equal '0', fields(company_id)[295]
      assert_equal expected_paid, fields(company_id)[239]
      assert_equal expected_paid, fields(company_id)[294]
      assert_equal '60', fields(new_company)[294]
      assert_equal '60', fields(new_company)[293]
      assert_equal '0', fields(new_company)[239]
      assert_equal '0', fields(new_company)[292]
      assert_equal company_id, Issue.find(payment_id).parent_id
      assert_equal 8, Issue.find(payment_id).status_id
      assert_equal '80', fields(payment_id)[294], 'closed payment stays unchanged'
      assert_nil result[:mapping][payment_id], 'closed payment must not be cloned'
      assert_equal 0, Journal.where(journalized_type: 'Issue', journalized_id: payment_id).count
    end
    assert_empty result[:moved_payment_ids]
  end

  def test_case_four_skips_fully_closed_company_and_handles_no_payment_company
    # Selected item has 1 partial company, 1 finished company, and 1 open
    # company without payments. Another sibling issue under same tender is
    # completely unrelated and must not be cloned or altered.
    active = node(@item, 3)
    finished = node(@item, 92)
    empty = node(@item, 3)
    paid_payment = node(active, 8)
    finished_payment = node(finished, 8)
    sibling = node(@root, 2)
    sibling_company = node(sibling, 3)
    CustomValue.where(customized_type: 'Issue', customized_id: active, custom_field_id: 292).update_all(value: '23')
    CustomValue.where(customized_type: 'Issue', customized_id: active, custom_field_id: 293).update_all(value: '77')
    CustomValue.where(customized_type: 'Issue', customized_id: empty, custom_field_id: 292).update_all(value: '0')
    CustomValue.where(customized_type: 'Issue', customized_id: empty, custom_field_id: 294).update_all(value: '40')
    CustomValue.where(customized_type: 'Issue', customized_id: finished, custom_field_id: 294).update_all(value: '9999')
    saved_sibling = [Issue.find(sibling).status_id, fields(sibling), fields(sibling_company)]
    saved_finished = [Issue.find(finished).status_id, fields(finished), fields(finished_payment)]
    Issue.rebuild_single_tree!(@root)
    result = engine.execute_direct!
    assert_equal 'closed_only', result[:scenario_key]
    assert_equal [@item, active, empty].sort, result[:mapping].keys.sort
    assert_equal saved_sibling, [Issue.find(sibling).status_id, fields(sibling), fields(sibling_company)]
    assert_equal saved_finished, [Issue.find(finished).status_id, fields(finished), fields(finished_payment)]
    assert_equal 0, Journal.where(journalized_type: 'Issue', journalized_id: finished).count
    assert_equal 0, Journal.where(journalized_type: 'Issue', journalized_id: paid_payment).count
    new_item = result[:new_issue_id]
    assert_equal '23', fields(@item)[68]
    assert_equal '23', fields(@item)[294]
    assert_equal '23', fields(@item)[239]
    assert_equal '0', fields(@item)[293]
    assert_equal '0', fields(@item)[295]
    assert_equal '117', fields(new_item)[68]
    assert_equal '117', fields(new_item)[294]
    assert_equal '117', fields(new_item)[293]
    assert_equal '77', fields(result[:mapping][active])[294]
    assert_equal '77', fields(result[:mapping][active])[293]
    assert_equal '40', fields(result[:mapping][empty])[294]
    assert_equal '40', fields(result[:mapping][empty])[293]
    assert_equal '0', fields(empty)[239]
    assert_equal '0', fields(empty)[294]
    assert_equal '0', fields(empty)[292]
    assert_equal '0', fields(empty)[293]
    assert_equal active, Issue.find(paid_payment).parent_id
    assert_equal finished, Issue.find(finished_payment).parent_id
    assert_equal @root, Issue.find(new_item).parent_id
    assert_nil result[:mapping][sibling]
    assert_nil result[:mapping][finished]
  end

  def test_case_two_numbers_flow_from_saved_new_item_to_only_new_companies
    old_company = node(@item, 3)
    second_old_company = node(@item, 3)
    Issue.rebuild_single_tree!(@root)
    result = engine.execute_direct!
    new_item = Issue.find(result[:new_issue_id])
    new_company = result[:mapping].fetch(old_company)
    second_new_company = result[:mapping].fetch(second_old_company)
    {536 => '0012', 537 => '034', 418 => '0056'}.each do |field_id, value|
      CustomValue.where(customized_type: 'Issue', customized_id: new_item.id,
                        custom_field_id: field_id).update_all(value: value)
    end
    RedmineAmanatMigration::RunIndex.invalidate!
    RedmineAmanatMigration::NumberingInheritance.sync!(issue: new_item, user: @user)
    [new_company, second_new_company].each do |company_id|
      assert_equal '0012', fields(company_id)[536]
      assert_equal '034', fields(company_id)[537]
      assert_equal '0056', fields(company_id)[418]
    end
    assert_nil fields(old_company)[536]
    assert_nil fields(second_old_company)[536]
    assert_equal '80', fields(new_company)[294]
    journal_count = ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM journals WHERE journalized_id=#{new_company}")
    assert_equal 2, journal_count
    RedmineAmanatMigration::NumberingInheritance.sync!(issue: new_item, user: @user)
    assert_equal journal_count, ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM journals WHERE journalized_id=#{new_company}")
  end

  def test_journal_failure_rolls_back_the_whole_migration
    Issue.rebuild_single_tree!(@root)
    count = Issue.count
    failing = Class.new(HarnessEngine) { def record_migration_journals! = raise('Injected journal failure') }
    assert_raises(RuntimeError) { engine(failing).execute_direct! }
    assert_equal count, Issue.count
    assert_equal 0, ActiveRecord::Base.connection.select_value('SELECT COUNT(*) FROM amanat_migration_runs')
    assert_equal 0, ActiveRecord::Base.connection.select_value('SELECT COUNT(*) FROM journals')
  end

  def test_independent_source_snapshots_and_purchase_links
    @options['item_financial_rules'] = {'no_company' => {'old' => {'293' => 'zero'}, 'new' => {'68' => 'field:293', '600' => 'same'}}}
    ActiveRecord::Base.connection.execute("INSERT INTO purchase_links (issue_id,purchase_id) VALUES (#{@item},123)")
    Issue.rebuild_single_tree!(@root)
    result = engine.execute_direct!
    assert_equal '60', fields(result[:new_issue_id])[68]
    assert_equal '17', fields(result[:new_issue_id])[600]
    assert_equal '0', fields(@item)[293]
    assert_equal 2, ActiveRecord::Base.connection.select_value('SELECT COUNT(*) FROM purchase_links')
  end
  def test_rollback_removes_copied_files_and_all_database_changes
    seed_documents(@item)
    Issue.rebuild_single_tree!(@root)
    counts = [Issue.count, CustomValue.count, Attachment.count, Dir.children(@dir).sort]
    klass = Class.new(HarnessEngine) { def record_run!(_result) = raise('Injected audit failure') }
    assert_raises(RuntimeError) { engine(klass).execute_direct! }
    assert_equal counts, [Issue.count, CustomValue.count, Attachment.count, Dir.children(@dir).sort]
    assert_equal 2, Issue.find(@item).status_id
  end
  def test_missing_file_aborts_before_mutation
    docs = seed_documents(@item)
    File.delete(Attachment.find(docs[2]).diskfile)
    Issue.rebuild_single_tree!(@root)
    count = Issue.count
    assert_raises(RedmineAmanatMigration::Error) { engine.execute_direct! }
    assert_equal count, Issue.count
    assert_equal 2, Issue.find(@item).status_id
  end
  def test_wrong_document_owner_aborts_before_mutation
    cv = cf(@item,700,'')
    doc = file('Issue',@item,'wrong.pdf')
    CustomValue.where(id:cv).update_all(value:doc.to_s)
    Issue.rebuild_single_tree!(@root)
    assert_raises(RedmineAmanatMigration::Error) { engine.execute_direct! }
    assert_equal 2, Issue.find(@item).status_id
  end
end

