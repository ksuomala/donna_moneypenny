# The loan's yearly interest rate in percent (4.25 is 4,25 %), nil while it isn't known.
class AddInterestRateToLoans < ActiveRecord::Migration[8.1]
  def change
    add_column :loans, :interest_rate, :decimal, precision: 6, scale: 3
  end
end
