# frozen_string_literal: true

class CreateAmanatMigrationFinancialSnapshots < ActiveRecord::Migration[6.0]
  def change
    create_table :amanat_migration_financial_snapshots do |t|
      t.integer :migration_run_id, null: false
      t.integer :source_issue_id, null: false
      t.integer :new_issue_id, null: false
      t.text :financial_values_json, null: false
      t.timestamps null: false
    end
    add_index :amanat_migration_financial_snapshots, :migration_run_id,
              unique: true, name: 'index_amanat_fin_snapshots_on_run'
    add_index :amanat_migration_financial_snapshots, :source_issue_id,
              name: 'index_amanat_fin_snapshots_on_source'
  end
end
