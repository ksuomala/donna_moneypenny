# Things owned outside the bank accounts (Asset): how much is held from a day on
# (asset_quantities) and what one unit was worth in euros at a time (asset_prices), logged by
# hand or fetched from the market named in price_source with price_source_params.
class CreateAssets < ActiveRecord::Migration[8.1]
  def change
    create_table :assets do |t|
      t.references :user, foreign_key: true
      t.string :name, null: false
      t.string :price_source
      t.json :price_source_params
      t.timestamps
      t.index [ :user_id, :name ], unique: true
    end

    create_table :asset_quantities do |t|
      t.references :asset, null: false, foreign_key: true, index: false
      t.date :on, null: false
      t.decimal :quantity, precision: 24, scale: 8, null: false
      t.timestamps
      t.index [ :asset_id, :on ], unique: true
    end

    create_table :asset_prices do |t|
      t.references :asset, null: false, foreign_key: true, index: false
      t.datetime :at, null: false
      t.decimal :price, precision: 20, scale: 8, null: false
      t.string :source, null: false, default: "manual"
      t.timestamps
      t.index [ :asset_id, :at ], unique: true
    end
  end
end
