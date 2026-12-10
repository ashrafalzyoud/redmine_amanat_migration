class CreateAmanatMigrationRuns < ActiveRecord::Migration[6.0]
  def change
    create_table :amanat_migration_runs do |t|
      t.integer :source_issue_id, null: false
      t.integer :new_issue_id, null: false
      t.integer :user_id, null: false
      t.string :scenario, null: false
      t.string :snapshot_digest, null: false
      t.text :report_json, null: false
      t.timestamps null: false
    end
    add_index :amanat_migration_runs, :source_issue_id,
              unique: true, name: 'index_amanat_runs_on_source_issue'
    add_index :amanat_migration_runs, :new_issue_id,
              name: 'index_amanat_runs_on_new_issue'
  end
end
