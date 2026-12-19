# frozen_string_literal: true

module RedmineAmanatMigration
  # Splits display rows into one section per project. With one project (or none)
  # there is a single section without a project, so the screen looks as before.
  module ProjectGroups
    def self.groups(items)
      projects = items.map { |item| yield(item) }
      return [[nil, items]] if projects.compact.map(&:id).uniq.size <= 1

      items.zip(projects).group_by { |_item, project| project&.id }
           .map { |_id, pairs| [pairs.first[1], pairs.map(&:first)] }
    end

    def self.multiple?(groups)
      groups.size > 1 || !groups.first&.first.nil?
    end
  end
end
