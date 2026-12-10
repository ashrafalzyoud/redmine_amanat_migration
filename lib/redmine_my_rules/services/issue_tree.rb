# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Tree questions answered in SQL instead of loading every descendant issue.
    module IssueTree
      module_function

      # Same answer as `!issue.descendants.find { |d| !d.closed? }` but with one
      # EXISTS query and no per-descendant status loading.
      def no_open_descendants?(issue)
        relation = issue.descendants
        unless relation.respond_to?(:joins)
          return relation.none? { |descendant| !descendant.closed? }
        end

        !relation.joins(:status).where(IssueStatus.table_name => { is_closed: false }).exists?
      end
    end
  end
end
