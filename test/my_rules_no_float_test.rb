# frozen_string_literal: true

require_relative 'test_helper'

# Money must never pass through Float. This guard fails when a Float
# conversion appears in the files that compute or store financial values.
class NoFloatInFinancialCodeTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  GLOBS = %w[
    lib/redmine_my_rules/services/financial_*.rb
    lib/redmine_my_rules/services/tender_*.rb
    lib/redmine_my_rules/services/item_rebuild.rb
    lib/redmine_my_rules/services/custom_value_sum.rb
    lib/redmine_my_rules/services/position_audit.rb
    lib/redmine_my_rules/rules/rollups/*.rb
    lib/redmine_amanat_migration/position_summary.rb
    app/views/amanat_position_summary/*.erb
    app/views/amanat_migrations/project_financial*.erb
    app/views/amanat_migrations/project_annual_reserves.html.erb
    app/views/amanat_migrations/project_budget_links.html.erb
  ].freeze
  # done_ratio is a percentage, not money.
  ALLOWED = { 'lib/redmine_my_rules/services/financial_position_calculator.rb' => ['average(:done_ratio).to_f'],
              'lib/redmine_my_rules/services/financial_math.rb' => ['`value.to_f.round(3)`'] }.freeze

  def test_no_float_conversions_in_financial_files
    offenders = []
    GLOBS.flat_map { |glob| Dir[File.join(ROOT, glob)] }.uniq.each do |path|
      relative = path.sub("#{ROOT}/", '')
      File.readlines(path, encoding: 'UTF-8').each_with_index do |line, index|
        next unless line =~ /\.to_f\b|\bFloat\(/
        next if Array(ALLOWED[relative]).any? { |allowed| line.include?(allowed) }

        offenders << "#{relative}:#{index + 1}"
      end
    end
    assert_empty offenders, "Float conversion in financial code: #{offenders.join(', ')}"
  end
end
