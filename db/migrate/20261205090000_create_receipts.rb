# Shop receipts and what was bought on them. A receipt is the file as it was sent in
# (receipt_files, kept so it can be read again) and, once read, its merchant, total and one
# purchase per product line. A bank transaction that paid for a receipt points at it.
class CreateReceipts < ActiveRecord::Migration[8.1]
  def change
    create_table :merchants do |t|
      t.references :user, foreign_key: true
      t.string :name, null: false
      t.timestamps
      t.index [ :user_id, :name ], unique: true
    end

    create_table :products do |t|
      t.references :user, foreign_key: true
      t.string :name, null: false
      t.timestamps
      t.index [ :user_id, :name ], unique: true
    end

    create_table :receipts do |t|
      t.references :user, foreign_key: true
      t.references :merchant, foreign_key: true
      t.string :status, null: false, default: "reading"
      t.string :error
      t.string :store
      t.string :number
      t.datetime :purchased_at
      t.decimal :total, precision: 12, scale: 2
      t.string :card
      t.string :checksum, null: false
      t.timestamps
      t.index [ :user_id, :checksum ], unique: true
    end

    create_table :receipt_files do |t|
      t.references :receipt, null: false, foreign_key: true, index: { unique: true }
      t.string :filename
      t.string :content_type, null: false
      t.binary :data, limit: 16.megabytes, null: false
      t.timestamps
    end

    create_table :purchases do |t|
      t.references :receipt, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: true
      t.integer :position, null: false
      t.string :name, null: false
      t.decimal :quantity, precision: 12, scale: 3, null: false
      t.string :unit, null: false
      t.decimal :unit_price, precision: 12, scale: 4, null: false
      t.decimal :amount, precision: 12, scale: 2, null: false
      t.decimal :discount, precision: 12, scale: 2, null: false, default: 0
      t.timestamps
    end

    add_reference :bank_transactions, :receipt, foreign_key: { on_delete: :nullify }
  end
end
