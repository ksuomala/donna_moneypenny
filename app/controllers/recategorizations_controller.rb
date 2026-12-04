# Moves one of the signed-in user's transactions to another of their categories, from its row
# on the stats page.
class RecategorizationsController < ApplicationController
  def create
    transaction_id, category_id = params.expect(:transaction_id, :category_id).map(&:to_i)
    result = BankTransactions::Categorization.reassign({ transaction_id => category_id }, user: Current.user)

    if result.applied.any?
      redirect_back_or_to stats_path, notice: "Moved to #{Current.user.transaction_categories.find(category_id).name}."
    else
      redirect_back_or_to stats_path, alert: "Transaction not moved."
    end
  rescue ArgumentError
    redirect_back_or_to stats_path, alert: "Transaction not moved: choose one of your categories."
  end
end
