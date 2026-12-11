class CreateAmanatPerformanceSnapshots < ActiveRecord::Migration[5.2]
  def change
    create_table :amanat_performance_snapshots do |t|
      t.string :label, null: false
      t.text :payload, null: false
      t.datetime :captured_at, null: false
    end
    add_index :amanat_performance_snapshots, :captured_at
  end
end
