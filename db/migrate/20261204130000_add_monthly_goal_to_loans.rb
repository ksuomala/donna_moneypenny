# What the user plans to pay on the loan each month, in euros: nil for a loan that gets
# whatever is left after the others, 0 for one that isn't being paid.
class AddMonthlyGoalToLoans < ActiveRecord::Migration[8.1]
  def change
    add_column :loans, :monthly_goal, :decimal, precision: 12, scale: 2
  end
end
