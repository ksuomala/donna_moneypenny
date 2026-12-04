# The day the user was last reminded on Telegram to record their loans' balances
# (Telegram::LoanBalanceReminder).
class AddLoanBalancesRemindedOnToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :loan_balances_reminded_on, :date
  end
end
