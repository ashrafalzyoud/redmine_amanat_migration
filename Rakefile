require 'rake/testtask'
require 'rbconfig'
require 'bundler'
require 'open3'
require 'json'
require 'tempfile'

PLUGIN_DIR = File.expand_path(__dir__)
AMANAT_TEST_DIR = File.join(PLUGIN_DIR, 'test', 'amanat_migration')
AMANAT_DATABASE_TEST = File.join(AMANAT_TEST_DIR, 'amanat_engine_database_test.rb')

def resolved_redmine_test_database_config
  redmine_root = File.expand_path('../..', PLUGIN_DIR)
  code = 'require "json"; c=ActiveRecord::Base.connection; cfg=ActiveRecord::Base.connection_db_config.configuration_hash; puts "AMANAT_TEST_DB_CONFIG=#{JSON.generate({config: cfg, adapter: c.adapter_name, database: c.select_value("SELECT DATABASE()")})}"'
  stdout, status = Open3.capture2e({ 'RAILS_ENV' => 'test' }, RbConfig.ruby,
                                   File.join(redmine_root, 'bin', 'rails'), 'runner', code,
                                   chdir: redmine_root)
  raise "Could not load Redmine test DB config: #{stdout.lines.last(12).join}" unless status.success?

  line = stdout.lines.find { |entry| entry.start_with?('AMANAT_TEST_DB_CONFIG=') }
  raise 'Rails runner did not return the active test DB config' unless line

  result = JSON.parse(line.split('=', 2).last)
  config = result.fetch('config').transform_keys(&:to_s)
  adapter = result.fetch('adapter').to_s
  database = result.fetch('database').to_s
  unless adapter.casecmp('Mysql2').zero? && config['adapter'].to_s == 'mysql2' &&
         config['database'].to_s == database && database.end_with?('_test')
    raise "Refusing DB test: expected active MySQL2 *_test config, got adapter=#{adapter.inspect} database=#{database.inspect}"
  end
  config
end

def run_amanat_tests(files)
  ruby = RbConfig.ruby
  failures = []
  database_config_file = nil
  begin
    files.each do |file|
      puts "[TEST] #{File.basename(file)}"
      begin
        command = [ruby, "-I#{File.join(PLUGIN_DIR, 'test')}", file]
        if File.expand_path(file) == AMANAT_DATABASE_TEST
          unless database_config_file
            database_config_file = Tempfile.new('amanat-test-db-config')
            database_config_file.chmod(0o600)
            database_config_file.write(JSON.generate(resolved_redmine_test_database_config))
            database_config_file.flush
          end
          sh({ 'RAILS_ENV' => 'test', 'AMANAT_TEST_DB_CONFIG_FILE' => database_config_file.path }, *command)
        else
          sh(*command)
        end
      rescue StandardError => e
        failures << [File.basename(file), e.message]
        puts "[FAIL] #{File.basename(file)}: #{e.message}"
      end
    end
    puts "Amanat test files: #{files.length - failures.length} passed, #{failures.length} failed"
    abort "Amanat test files failed: #{failures.map(&:first).join(', ')}" unless failures.empty?
  ensure
    database_config_file.close! if database_config_file
  end
end

Rake::TestTask.new(:test_my_rules) do |t|
  t.libs << File.join(PLUGIN_DIR, 'test')
  t.pattern = File.join(PLUGIN_DIR, 'test', 'my_rules_*_test.rb')
  t.warning = false
end

desc 'Run Amanat tests against isolated fixtures; the database integration test uses MySQL temporary tables'
task :test_amanat_migration do
  files = Dir[File.join(AMANAT_TEST_DIR, '*_test.rb')].sort
  run_amanat_tests(files)
end

desc 'Run only the MySQL integration harness against the configured *_test database'
task :test_amanat_database do
  run_amanat_tests([AMANAT_DATABASE_TEST])
end

task test: :test_my_rules
task :test_all do
  failures = []
  %i[test_my_rules test_amanat_migration].each do |task_name|
    begin
      Rake::Task[task_name].invoke
    rescue StandardError => e
      failures << [task_name, e.message]
      puts "[FAIL] #{task_name}: #{e.message}"
    end
  end
  abort "Test groups failed: #{failures.map(&:first).join(', ')}" unless failures.empty?
end
task default: :test

