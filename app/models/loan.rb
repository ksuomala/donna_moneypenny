class Loan < ApplicationRecord
  include OwnedByUser

  has_many :balances, class_name: "LoanBalance", dependent: :destroy
  has_many :bank_transactions, dependent: :nullify
  has_many :financed_categories, class_name: "TransactionCategory", foreign_key: :financing_loan_id, dependent: :nullify

  validates :name, presence: true, uniqueness: { scope: :user_id }
  validates :creditor, :currency, presence: true
  # Percent a year (loans:interest_rate); nil while we don't know it.
  validates :interest_rate, numericality: { greater_than_or_equal_to: 0, less_than: 100 }, allow_nil: true
  # The planned payment a month (loans:monthly_goal): nil for a loan paid with whatever is left
  # after the planned ones, 0 for one that isn't being paid.
  validates :monthly_goal, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true

  # What we owe on a given day, or nil before the first balance we know of.
  #
  # Bank loans charge interest, so their balance comes only from recorded balances (e.g. from
  # loan statements). Interest-free private loans have balance_from_transactions set: their
  # balance is the latest recorded one plus every linked transaction booked after it, since
  # money received (positive) adds to the debt and payments (negative) reduce it.
  def balance_on(date)
    snapshot = snapshot_on(date)
    return unless snapshot
    return snapshot.balance unless balance_from_transactions?

    snapshot.balance + moved_since(snapshot, date).sum(:amount)
  end

  def balance
    balance_on(BankAccount.today)
  end

  # Whether balance_on(date) is what was really owed that day: a recorded balance goes out of
  # date once money moves on the loan after it, since we don't know how much of it was interest.
  def balance_current_on?(date)
    snapshot = snapshot_on(date)
    return false unless snapshot

    balance_from_transactions? || moved_since(snapshot, date).none?
  end

  # Sets the investments this loan was taken for (loans:finance), in place of the earlier ones.
  def finance!(categories)
    transaction do
      financed_categories.where.not(id: categories).update_all(financing_loan_id: nil)
      categories.each { |category| category.update!(financing_loan: self) }
    end
  end

  private

  def snapshot_on(date) = balances.where(on: ..date).order(:on).last
  def moved_since(snapshot, date) = bank_transactions.booked.where(occurred_on: (snapshot.on + 1)..date)
end
