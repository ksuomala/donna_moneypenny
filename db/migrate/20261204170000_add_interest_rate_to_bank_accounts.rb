# A credit card's yearly interest rate in percent, like loans.interest_rate: nil while it isn't known.
class AddInterestRateToBankAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :bank_accounts, :interest_rate, :decimal, precision: 6, scale: 3
  end
end
