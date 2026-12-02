# Payments charged every month (Subscription). missing_notified_for is the day a payment was
# expected and told about as missing, so each missing payment is told about once.
class CreateSubscriptions < ActiveRecord::Migration[8.1]
  def change
    create_table :subscriptions do |t|
      t.references :user, foreign_key: true
      t.string :name, null: false
      t.string :counterparty, null: false
      t.string :reference
      t.decimal :amount, precision: 12, scale: 2, null: false
      t.boolean :active, default: true, null: false
      t.date :missing_notified_for
      t.timestamps
      t.index [ :user_id, :name ], unique: true
    end
  end
end
