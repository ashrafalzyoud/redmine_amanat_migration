# frozen_string_literal: true
class AddReversalSupport < ActiveRecord::Migration[6.0]
  def change
    add_column :amanat_migration_runs, :reversal_json, :text, limit: 1_073_741_824
    create_table :amanat_migration_reversals do |t|
      t.integer :original_run_id, null: false
      t.integer :source_issue_id, null: false
      t.integer :new_issue_id, null: false
      t.integer :migration_user_id, null: false
      t.integer :reversed_by_user_id, null: false
      t.string :scenario, null: false
      t.text :report_json, null: false
      t.datetime :reversed_at, null: false
    end
    add_index :amanat_migration_reversals, :source_issue_id
    add_index :amanat_migration_reversals, :original_run_id
  end
end
