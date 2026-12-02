# paying_off marks the loans the user is clearing (BankTransactions::DebtPayoff), as opposed to
# long-term ones like a mortgage. An investment category's financing loan is the loan taken for
# it, so its payments count against that investment (Stats#investments).
class AddPayoffAndFinancingToLoans < ActiveRecord::Migration[8.1]
  def change
    add_column :loans, :paying_off, :boolean, default: false, null: false
    add_reference :transaction_categories, :financing_loan, foreign_key: { to_table: :loans, on_delete: :nullify }
  end
end
