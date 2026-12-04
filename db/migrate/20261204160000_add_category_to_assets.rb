# The category the asset's money moves through: an investment's (an apartment's rent and
# costs) or an excluded one for what is paid into and taken out of a holding. Several assets
# can share one.
class AddCategoryToAssets < ActiveRecord::Migration[8.1]
  def change
    add_reference :assets, :category, foreign_key: { to_table: :transaction_categories, on_delete: :nullify }
  end
end
