class CreateAmanatFinancialFollowups < ActiveRecord::Migration[5.2]
  def change
    create_table :amanat_financial_followups do |t|
      t.string :operation, null: false
      t.string :state, null: false
      t.text :payload, null: false
      t.text :result
      t.timestamps
    end
    add_index :amanat_financial_followups, [:state, :id]
  end
end
