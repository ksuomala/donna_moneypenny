require "test_helper"

class LoanTest < ActiveSupport::TestCase
  setup do
    connection = BankConnection.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", name: "Käyttötili", currency: "EUR")
  end

  def transaction(ref, on, amount, loan, status: "booked")
    @account.bank_transactions.create!(entry_reference: ref, status: status, occurred_on: Date.iso8601(on), amount: amount, currency: "EUR", loan: loan)
  end

  test "a bank loan's balance is the latest recorded one" do
    loan = Loan.create!(name: "Mortgage", creditor: "Nordea")
    loan.balances.create!(on: Date.new(2026, 4, 21), balance: 250_000)
    loan.balances.create!(on: Date.new(2026, 9, 30), balance: 246_000)
    transaction("p", "2026-06-02", -1200, loan)

    assert_nil loan.balance_on(Date.new(2026, 4, 20))
    assert_equal 250_000, loan.balance_on(Date.new(2026, 6, 30))
    assert_equal 246_000, loan.balance_on(Date.new(2026, 10, 1))
  end

  test "a bank loan's recorded balance is current until money moves on the loan" do
    loan = Loan.create!(name: "Mortgage", creditor: "Nordea")
    loan.balances.create!(on: Date.new(2026, 5, 31), balance: 250_000)
    transaction("same day", "2026-05-31", -1200, loan)
    transaction("hold", "2026-06-10", -1200, loan, status: "pending")
    transaction("p", "2026-06-15", -1200, loan)

    assert_not loan.balance_current_on?(Date.new(2026, 5, 30))
    assert loan.balance_current_on?(Date.new(2026, 6, 14))
    assert_not loan.balance_current_on?(Date.new(2026, 6, 15))

    loan.balances.create!(on: Date.new(2026, 6, 30), balance: 249_000)
    assert loan.balance_current_on?(Date.new(2026, 7, 31))
  end

  test "an interest-free loan's balance is current from its first recorded one" do
    loan = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    loan.balances.create!(on: Date.new(2026, 3, 31), balance: 0)
    transaction("out", "2026-04-01", 20_000, loan)

    assert_not loan.balance_current_on?(Date.new(2026, 3, 30))
    assert loan.balance_current_on?(Date.new(2026, 4, 30))
  end

  test "an interest-free loan's balance follows its booked transactions" do
    loan = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    loan.balances.create!(on: Date.new(2026, 3, 31), balance: 0)
    transaction("out", "2026-04-01", 20_000, loan)
    transaction("p1", "2026-05-15", -500, loan)
    transaction("p2", "2026-06-15", -500, loan)
    transaction("hold", "2026-06-20", -500, loan, status: "pending")

    assert_equal 0, loan.balance_on(Date.new(2026, 3, 31))
    assert_equal 20_000, loan.balance_on(Date.new(2026, 4, 30))
    assert_equal 19_000, loan.balance_on(Date.new(2026, 6, 30))
  end

  test "a recorded balance resets an interest-free loan's running total" do
    loan = Loan.create!(name: "Loan from family", creditor: "Family", balance_from_transactions: true)
    loan.balances.create!(on: Date.new(2026, 5, 10), balance: 0)
    transaction("a", "2026-05-11", 1_000, loan)
    loan.balances.create!(on: Date.new(2026, 5, 31), balance: 700)
    transaction("b", "2026-06-01", 1_000, loan)

    assert_equal 1_700, loan.balance_on(Date.new(2026, 6, 30))
  end

  test "deleting a loan unlinks its transactions" do
    loan = Loan.create!(name: "Car loan", creditor: "Bank")
    linked = transaction("a", "2026-09-02", 9_000, loan)

    loan.destroy

    assert_nil linked.reload.loan_id
  end

  test "the investments a loan was taken for are set as a whole, and only investments of the same user qualify" do
    investment = TransactionCategory.create!(name: "Investment", kind: :investment)
    flat, other_flat = [ "Apartment A", "Apartment B" ].map { |name| TransactionCategory.create!(name:, kind: :investment, parent: investment) }
    loan = Loan.create!(name: "Investment loan", creditor: "Nordea")

    loan.finance!([ flat, other_flat ])
    assert_equal [ flat, other_flat ], loan.financed_categories.order(:name)

    loan.finance!([ other_flat ])
    assert_equal [ other_flat ], loan.financed_categories.reload
    assert_nil flat.reload.financing_loan

    groceries = TransactionCategory.create!(name: "Groceries", kind: :expense)
    assert_raises(ActiveRecord::RecordInvalid) { loan.finance!([ groceries ]) }
    theirs = TransactionCategory.create!(name: "Apartment C", kind: :investment, user: User.where.not(id: User.owner.id).first)
    assert_raises(ActiveRecord::RecordInvalid) { loan.finance!([ theirs ]) }
    assert_equal [ other_flat ], loan.financed_categories.reload, "a failed change leaves the earlier ones"
  end

  test "the monthly goal is an amount, zero for a loan that isn't paid, or left out" do
    loan = Loan.new(name: "Car loan", creditor: "Nordea Rahoitus")

    [ nil, 0, "300.50" ].each do |goal|
      loan.monthly_goal = goal
      assert loan.valid?
    end

    loan.monthly_goal = -1
    assert_not loan.valid?
  end

  test "the interest rate is a yearly percentage, or left out while it isn't known" do
    loan = Loan.new(name: "Car loan", creditor: "Nordea Rahoitus")
    assert loan.valid?

    loan.interest_rate = "4.25"
    assert loan.valid?
    assert_equal BigDecimal("4.25"), loan.interest_rate

    [ -1, 100 ].each do |rate|
      loan.interest_rate = rate
      assert_not loan.valid?
    end
  end
end
