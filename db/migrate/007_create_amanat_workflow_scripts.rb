# frozen_string_literal: true

class CreateAmanatWorkflowScripts < ActiveRecord::Migration[5.2]
  def change
    create_table :amanat_workflow_scripts do |t|
      t.string :script_path, null: false
      t.text :source, null: false
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :amanat_workflow_scripts, :script_path, unique: true
  end
end
