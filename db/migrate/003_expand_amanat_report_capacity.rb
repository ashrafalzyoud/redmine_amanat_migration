# frozen_string_literal: true

class ExpandAmanatReportCapacity < ActiveRecord::Migration[6.0]
  def up
    return unless connection.adapter_name.match?(/mysql/i)

    change_column :amanat_migration_runs, :report_json, :text, limit: 16_777_215, null: false
    change_column :amanat_migration_reversals, :report_json, :text, limit: 16_777_215, null: false
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Reducing report capacity could truncate audit records'
  end
end
