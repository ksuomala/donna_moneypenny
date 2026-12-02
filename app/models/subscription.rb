# A payment charged every month: a streaming service, electricity, internet, a maintenance fee.
# Its payments are the user's booked money out to a counterparty whose name contains
# counterparty, with the reference when two subscriptions share a payee. amount is what it
# usually costs. Found in the history with subscriptions:detect
# (BankTransactions::Subscriptions) and kept with subscriptions:upsert and subscriptions:toggle.
#
# The next payment is expected a month after the last one. Once it is GRACE days late it counts
# as missing: the stats page shows it and Telegram::MissingPayments tells the user, once.
class Subscription < ApplicationRecord
  include OwnedByUser

  GRACE = 7

  # expected_on is nil until a first payment is seen, and such a subscription is never missing.
  Status = Data.define(:subscription, :last_payment, :expected_on, :missing) do
    def missing? = missing
  end

  normalizes :name, :counterparty, with: ->(value) { value.squish }
  normalizes :reference, with: ->(value) { CategorizationRule.normalize_reference(value) }

  validates :name, presence: true, uniqueness: { scope: :user_id, case_sensitive: false }
  validates :counterparty, presence: true
  validates :amount, numericality: { greater_than: 0 }

  scope :active, -> { where(active: true) }

  def matches?(transaction)
    transaction.amount.negative? && transaction.counterparty_name.to_s.squish.downcase.include?(counterparty.downcase) &&
      (reference.nil? || CategorizationRule.normalize_reference(transaction.reference_number) == reference)
  end

  # Newest first.
  def payments
    user.bank_transactions.booked.where(amount: ...0)
      .where("counterparty_name LIKE ?", "%#{self.class.sanitize_sql_like(counterparty)}%")
      .order(occurred_on: :desc, id: :desc).select { |transaction| matches?(transaction) }
  end

  def status(today)
    last_payment = payments.first
    expected_on = last_payment&.occurred_on&.next_month
    Status.new(subscription: self, last_payment:, expected_on:, missing: expected_on.present? && today > expected_on + GRACE)
  end
end
