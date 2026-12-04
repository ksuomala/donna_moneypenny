require "test_helper"

class BankTransactions::StatsTest < ActiveSupport::TestCase
  setup do
    connection = BankConnection.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", name: "Käyttötili", currency: "EUR")
    @groceries = TransactionCategory.create!(name: "Groceries", kind: :expense)
    @salary = TransactionCategory.create!(name: "Salary", kind: :income)
    @own = TransactionCategory.create!(name: "Own", exclude_from_stats: true)
    investment = TransactionCategory.create!(name: "Investment", kind: :investment)
    @flat = TransactionCategory.create!(name: "Apartment A", kind: :investment, parent: investment)
    @other_flat = TransactionCategory.create!(name: "Apartment B", kind: :investment, parent: investment)
    @range = Date.new(2026, 10, 1).all_month
  end

  def txn(amount, category, date: Date.new(2026, 10, 5), status: "booked")
    @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), status: status, occurred_on: date,
                                       amount: amount, currency: "EUR", transaction_category: category)
  end

  # Records created outside a request belong to the owner.
  def stats = BankTransactions::Stats.new(@range, user: User.owner)

  test "an investment's rent and costs net into one income" do
    txn(1000, @flat)
    txn(-280, @flat)
    txn(-100, @flat)

    assert_equal [ [ "Apartment A", 620 ] ], stats.incomes.map { [ it.name, it.amount ] }
    assert_empty stats.expenses
  end

  test "an investment that cost more than it brought in is an expense" do
    txn(500, @other_flat)
    txn(-800, @other_flat)

    assert_equal [ [ "Apartment B", 300 ] ], stats.expenses.map { [ it.name, it.amount ] }
    assert_empty stats.incomes
  end

  test "expenses are positive totals per category, net of refunds, largest first" do
    txn(-50, @groceries)
    txn(-30, @groceries)
    txn(10, @groceries)
    txn(-120, @flat)
    txn(3000, @salary)

    assert_equal [ [ "Apartment A", 120 ], [ "Groceries", 70 ] ], stats.expenses.map { [ it.name, it.amount ] }
    assert_equal [ [ "Salary", 3000 ] ], stats.incomes.map { [ it.name, it.amount ] }
    assert_equal 3000, stats.income_total
    assert_equal 190, stats.expense_total
    assert_equal 2810, stats.net
  end

  test "leaves out excluded categories, pending rows and other dates" do
    txn(-500, @own)
    txn(-40, @groceries, status: "pending")
    txn(-40, @groceries, date: Date.new(2026, 9, 30))

    assert_empty stats.expenses
    assert_empty stats.incomes
  end

  test "uncategorized money out is an expense and money in an income, not netted" do
    txn(-15, nil)
    txn(-5, nil)
    txn(100, nil)
    txn(-15, nil, status: "pending")

    assert_equal [ [ "Uncategorized", 20 ] ], stats.expenses.map { [ it.name, it.amount ] }
    assert_equal [ [ "Uncategorized", 100 ] ], stats.incomes.map { [ it.name, it.amount ] }
    assert stats.expenses.first.uncategorized?
  end

  test "a slice's transactions are listed largest first on its side, refunds and the other side last" do
    txn(-30, @groceries)
    txn(10, @groceries)
    txn(-50, @groceries)
    txn(-40, @groceries, status: "pending")
    txn(1000, @flat)
    txn(-280, @flat)
    txn(-15, nil)
    txn(100, nil)

    groceries, = stats.expenses
    assert_equal [ -50, -30, 10 ], stats.transactions(groceries, :expense).map(&:amount)
    flat = stats.incomes.find { it.name == "Apartment A" }
    assert_equal [ 1000, -280 ], stats.transactions(flat, :income).map(&:amount)
    uncategorized = stats.expenses.find(&:uncategorized?)
    assert_equal [ -15 ], stats.transactions(uncategorized, :expense).map(&:amount)
  end

  test "loans show their balance at the end of the range, its change and the money that moved" do
    friend = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    friend.balances.create!(on: Date.new(2026, 3, 31), balance: 0)
    @account.bank_transactions.create!(entry_reference: "out", occurred_on: Date.new(2026, 4, 1), amount: 20_000, currency: "EUR", loan: friend)
    @account.bank_transactions.create!(entry_reference: "p", occurred_on: Date.new(2026, 10, 15), amount: -500, currency: "EUR", loan: friend)
    Loan.create!(name: "Credit line", creditor: "Nordea")
    paid_off = Loan.create!(name: "Personal loan", creditor: "Nordea")
    paid_off.balances.create!(on: Date.new(2026, 3, 12), balance: 0)

    rows = stats.loans

    assert_equal [ "Credit line", "Loan from a friend" ], rows.map(&:name)
    assert_equal [ nil, nil, 0, 0 ], rows.first.to_h.values_at(:balance, :change, :taken, :paid)
    assert_equal [ 19_500, -500, 0, 500 ], rows.last.to_h.values_at(:balance, :change, :taken, :paid)
    assert_equal 19_500, stats.loan_total
  end

  test "loans taken and paid are summed over all loans" do
    friend = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    car = Loan.create!(name: "Car loan", creditor: "Nordea Rahoitus")
    [ [ friend, 5_000 ], [ friend, -300 ], [ car, 12_000 ], [ car, -250 ], [ car, -250 ] ].each_with_index do |(loan, amount), i|
      @account.bank_transactions.create!(entry_reference: "l#{i}", occurred_on: Date.new(2026, 10, 2), amount:, currency: "EUR", loan:)
    end
    @account.bank_transactions.create!(entry_reference: "old", occurred_on: Date.new(2026, 9, 2), amount: -999, currency: "EUR", loan: car)

    assert_equal 17_000, stats.loans_taken
    assert_equal 800, stats.loans_paid
  end

  test "cashflow is the net after loan payments, and borrowed money isn't income" do
    loans = TransactionCategory.create!(name: "Loans", exclude_from_stats: true)
    friend = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    txn(3_000, @salary)
    txn(-1_000, @groceries)
    txn(500, loans).update!(loan: friend)
    txn(-2_400, loans).update!(loan: friend)

    assert_equal 2_000, stats.net
    assert_equal(-400, stats.cashflow)
    assert_equal(-1_900, stats.debt_payments)
  end

  test "debt reduced is how far the balances fell, and the rest of the payments is interest" do
    loans = TransactionCategory.create!(name: "Loans", exclude_from_stats: true)
    car = Loan.create!(name: "Car loan", creditor: "Nordea Rahoitus")
    car.balances.create!(on: Date.new(2026, 9, 30), balance: 10_000)
    car.balances.create!(on: Date.new(2026, 10, 31), balance: 9_800)
    txn(-250, loans).update!(loan: car)
    friend = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    friend.balances.create!(on: Date.new(2026, 9, 30), balance: 1_000)
    txn(-300, loans).update!(loan: friend)
    card = CreditCard.create!(bank_connection: @account.bank_connection, uid: "card", name: "Credit Card", currency: "EUR")
    card.balances.create!(on: Date.new(2026, 9, 30), booked: -400)
    card.bank_transactions.create!(entry_reference: "buy", occurred_on: Date.new(2026, 10, 10), amount: -100, currency: "EUR")

    assert_equal(-550, stats.debt_payments)
    assert_equal 400, stats.debt_reduced
    assert_equal 50, stats.loan_interest
    assert_equal 0, stats.debt_reduced_unknown
    assert_equal 0, stats.loan_interest_unknown
  end

  test "interest is estimated from the loans' yearly rates, apart from what the payments show" do
    car = Loan.create!(name: "Car loan", creditor: "Nordea Rahoitus", interest_rate: 3.65)
    car.balances.create!(on: Date.new(2026, 9, 30), balance: 10_000)
    car.balances.create!(on: Date.new(2026, 10, 31), balance: 9_800)
    friend = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    friend.balances.create!(on: Date.new(2026, 9, 30), balance: 1_000)
    Loan.create!(name: "Mortgage", creditor: "Nordea", interest_rate: 3)

    # 3.65 % a year is 0.01 % a day: 31 days on the mean of 10 000 and 9 800
    assert_equal BigDecimal("30.69"), stats.loan_interest_estimate
    assert_equal 2, stats.loan_interest_estimate_unknown, "no rate, or no balance to count it on"
    assert_equal [ BigDecimal("3.65"), BigDecimal("30.69") ], stats.loans.first.to_h.values_at(:interest_rate, :interest_estimate)

    friend.update!(interest_rate: 0)
    later = BankTransactions::Stats.new(@range, user: User.owner)
    assert_equal BigDecimal("30.69"), later.loan_interest_estimate
    assert_equal 1, later.loan_interest_estimate_unknown

    car.update!(interest_rate: nil)
    friend.update!(interest_rate: nil)
    assert_nil BankTransactions::Stats.new(@range, user: User.owner).loan_interest_estimate
  end

  test "a loan paid after its last recorded balance isn't counted in debt reduced" do
    loans = TransactionCategory.create!(name: "Loans", exclude_from_stats: true)
    car = Loan.create!(name: "Car loan", creditor: "Nordea Rahoitus")
    car.balances.create!(on: Date.new(2026, 9, 30), balance: 10_000)
    txn(-250, loans).update!(loan: car)

    assert_equal [ 10_000, nil, 250 ], stats.loans.first.to_h.values_at(:balance, :change, :paid)
    assert_nil stats.debt_reduced
    assert_equal 1, stats.debt_reduced_unknown
    assert_nil stats.loan_interest
    assert_equal 1, stats.loan_interest_unknown

    friend = Loan.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true)
    friend.balances.create!(on: Date.new(2026, 9, 30), balance: 1_000)
    txn(-300, loans).update!(loan: friend)

    assert_equal 300, BankTransactions::Stats.new(@range, user: User.owner).debt_reduced
  end

  test "investments show what they received and cost, and what's left after their share of the loan taken for them" do
    loans = TransactionCategory.create!(name: "Loans", exclude_from_stats: true)
    TransactionCategory.create!(name: "Apartment C", kind: :investment, parent: @flat.parent)
    loan = Loan.create!(name: "Investment loan", creditor: "Nordea")
    loan.finance!([ @flat, @other_flat ])
    txn(1_000, @flat)
    txn(-280, @flat)
    txn(-50, @other_flat)
    txn(-800, loans).update!(loan:)
    txn(50_000, loans).update!(loan:)
    txn(-800, loans, date: Date.new(2026, 9, 12)).update!(loan:)

    first, second = stats.investments

    assert_equal [ "Apartment A", "Apartment B" ], stats.investments.map(&:name)
    assert_equal [ 1_000, 280, 720, "Investment loan", 400, 320 ], [ first.received, first.costs, first.net, first.loan, first.loan_paid, first.after_loan ]
    assert_equal [ 0, 50, -50, 400, -450 ], [ second.received, second.costs, second.net, second.loan_paid, second.after_loan ]
    total = stats.investment_total
    assert_equal [ 1_000, 330, 800, -130 ], [ total.received, total.costs, total.loan_paid, total.after_loan ]
  end

  test "an investment with nothing but payments on its loan is still listed" do
    loans = TransactionCategory.create!(name: "Loans", exclude_from_stats: true)
    loan = Loan.create!(name: "Investment loan", creditor: "Nordea")
    loan.finance!([ @flat ])
    txn(-800, loans).update!(loan:)

    assert_equal [ [ "Apartment A", -800 ] ], stats.investments.map { |row| [ row.name, row.after_loan ] }
  end

  test "a credit card is listed with the loans: what's owed, its change once snapshots cover the range, no taken or paid" do
    card = CreditCard.create!(bank_connection: @account.bank_connection, uid: "card", name: "Credit Card", currency: "EUR",
                              raw: { "credit_limit" => { "amount" => "5000", "currency" => "XXX" } })
    card.balances.create!(on: Date.new(2026, 10, 15), booked: -2345.67, available: 2654.33)
    [ [ "buy", -100 ], [ "interest", -5 ], [ "pay", 296 ], [ "hold", -50, "pending" ], [ "later", -50, "booked", Date.new(2026, 10, 20) ],
      [ "old", -999, "booked", Date.new(2026, 9, 2) ] ].each do |ref, amount, status, date|
      card.bank_transactions.create!(entry_reference: ref, status: status || "booked", occurred_on: date || Date.new(2026, 10, 10), amount:, currency: "EUR")
    end
    Loan.create!(name: "Credit line", creditor: "Nordea")

    rows = stats.loans

    assert_equal [ "Credit line", "Credit Card" ], rows.map(&:name)
    assert_nil rows.first.limit
    # Owed on 31 Oct: 2 345.67 + 50 booked after the snapshot. No snapshot by 30 Sep, so no change.
    assert_equal [ "Nordea", BigDecimal("2395.67"), nil, 0, 0, 5_000 ],
                 rows.last.to_h.values_at(:creditor, :balance, :change, :taken, :paid, :limit)
    assert_equal BigDecimal("2395.67"), stats.loan_total
    assert_equal 0, stats.loans_taken
    assert_equal 0, stats.loans_paid
  end

  test "accounts list the balance the bank last reported by the end of the range and its change" do
    @account.balances.create!(on: Date.new(2026, 9, 30), booked: 1000)
    @account.balances.create!(on: Date.new(2026, 10, 10), booked: 1500)
    @account.balances.create!(on: Date.new(2026, 10, 20), booked: 1200)
    @account.balances.create!(on: Date.new(2026, 11, 1), booked: 50)
    @account.bank_connection.bank_accounts.create!(uid: "acc-2", name: "EtuTili", currency: "EUR")
    CreditCard.create!(bank_connection: @account.bank_connection, uid: "card", name: "Credit Card", currency: "EUR")

    rows = stats.accounts

    assert_equal [ [ "Käyttötili", 1200, 200 ], [ "EtuTili", nil, nil ] ], rows.map { [ it.name, it.balance, it.change ] }
    assert_equal 1200, stats.account_total
    assert_equal 200, stats.account_change_total
  end

  test "account change total distinguishes missing history from gains and losses that cancel out" do
    before = Date.new(2026, 9, 30)
    after = Date.new(2026, 10, 15)
    savings = @account.bank_connection.bank_accounts.create!(uid: "savings", name: "Savings", currency: "EUR")
    @account.balances.create!(on: after, booked: 120)
    savings.balances.create!(on: after, booked: 80)
    assert_nil stats.account_change_total

    savings.balances.create!(on: before, booked: 100)
    assert_equal(-20, stats.account_change_total)

    @account.balances.create!(on: before, booked: 100)
    assert_equal 0, stats.account_change_total
  end

  test "a household combines the members' categories by name and leaves out payments between them" do
    other = User.where.not(id: User.owner.id).first
    their_connection = BankConnection.create!(user: other, session_id: "s2", aspsp_name: "Danske Bank", aspsp_country: "DK", valid_until: 1.month.from_now)
    their_account = their_connection.bank_accounts.create!(uid: "acc-2", currency: "DKK")
    their_groceries = TransactionCategory.create!(name: "Groceries", kind: :expense, user: other)
    their_housing = TransactionCategory.create!(name: "Housing", kind: :expense, user: other)
    loans = TransactionCategory.create!(name: "Loans", exclude_from_stats: true)
    User.owner.household_aliases.create!(name: "Owner Example")
    other.household_aliases.create!(name: "Alex Example")
    theirs = ->(amount, category, counterparty = nil) do
      their_account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), status: "booked", occurred_on: Date.new(2026, 10, 5),
                                              amount: amount, currency: "EUR", transaction_category: category, counterparty_name: counterparty)
    end

    txn(-100, @groceries)
    theirs.(-50, their_groceries)
    # Rent from them to the owner: Housing on their side, a hidden loan on the owner's. Out of the household either way.
    theirs.(-1355.40, their_housing, "OWNER EXAMPLE")
    txn(1350, loans).update!(counterparty_name: "ALEX EXAMPLE")
    # A payment to the owner's account at a bank that isn't connected: only their side exists, still out.
    theirs.(-642, their_housing, "Owner Example lunar")
    # A MobilePay payment from the owner names the service as the counterparty and the owner in the description.
    their_account.bank_transactions.create!(entry_reference: "mp", status: "booked", occurred_on: Date.new(2026, 10, 5), amount: 535,
                                            currency: "EUR", transaction_category: their_housing, counterparty_name: "VIPPS MOBILEPAY",
                                            description: "MobilePay Owner Example")
    # Their own rent to a landlord stays, and so does an uncategorized gift from someone else.
    theirs.(-600, their_housing, "Landlord")
    @account.bank_transactions.create!(entry_reference: "gift", status: "booked", occurred_on: Date.new(2026, 10, 6), amount: 20,
                                       currency: "EUR", counterparty_name: "A Friend")

    from_them = Loan.create!(name: "Loan from Alex", creditor: "Alex Example")
    from_them.bank_transactions << txn(2000, loans)
    from_parents = Loan.create!(name: "Car loan", creditor: "Alex's parents")
    from_parents.bank_transactions << txn(5000, loans)

    household = BankTransactions::Stats.new(@range, users: [ User.owner, other ])
    assert household.household?
    assert_equal [ "Car loan" ], household.loans.map(&:name)
    assert_equal [ [ "Housing", 600 ], [ "Groceries", 150 ] ], household.expenses.map { [ it.name, it.amount ] }
    assert_equal [ [ "Uncategorized", 20 ] ], household.incomes.map { [ it.name, it.amount ] }
    assert_equal BigDecimal("1997.40"), household.internal_transfers

    mine = BankTransactions::Stats.new(@range, users: [ User.owner ])
    assert_not mine.household?
    assert_equal [ [ "Groceries", 100 ] ], mine.expenses.map { [ it.name, it.amount ] }
    assert_equal 0, mine.internal_transfers
    assert_equal [ "Car loan", "Loan from Alex" ], mine.loans.map(&:name)
    theirs_only = BankTransactions::Stats.new(@range, users: [ other ])
    assert_equal [ [ "Housing", BigDecimal("2062.40") ], [ "Groceries", 50 ] ], theirs_only.expenses.map { [ it.name, it.amount ] }
  end

  test "cash withdrawn and not logged on the wallet is an expense of its own" do
    cash = TransactionCategory.create!(name: "Cash", exclude_from_stats: true)
    wallet = ManualAccount.create!(name: "Cash", currency: "EUR")
    txn(-100, cash)
    txn(-50, cash, date: Date.new(2026, 9, 30))
    wallet.record!(on: Date.new(2026, 10, 6), amount: -30, category: @groceries)
    wallet.record!(on: Date.new(2026, 10, 7), amount: -5)
    wallet.record!(on: Date.new(2026, 10, 8), amount: 20, counterparty: "K-Market")

    assert_equal [ [ "Uncategorized cash withdrawals", 85 ], [ "Groceries", 30 ], [ "Uncategorized", 5 ] ],
                 stats.expenses.map { [ it.name, it.amount ] }
    cash_line = stats.expenses.find { it.name == "Uncategorized cash withdrawals" }
    assert_equal [ -100, -30, -5, 20 ], stats.transactions(cash_line, :expense).map(&:amount)
  end

  test "cash still in the wallet by the counts is not spent" do
    cash = TransactionCategory.create!(name: "Cash", exclude_from_stats: true)
    wallet = ManualAccount.create!(name: "Cash", currency: "EUR")
    txn(-100, cash)
    wallet.record!(on: Date.new(2026, 10, 6), amount: -30, category: @groceries)
    wallet.record_balance!(on: Date.new(2026, 9, 30), balance: 10)
    wallet.record_balance!(on: Date.new(2026, 10, 20), balance: 60)

    assert_equal [ [ "Uncategorized cash withdrawals", 20 ] ], stats.expenses.map { [ it.name, it.amount ] }.reject { it.first == "Groceries" }
    assert_equal BigDecimal(60), wallet.balance_on(Date.new(2026, 10, 31))
  end

  test "no cash line when more was logged than withdrawn, or when Cash is still an expense" do
    TransactionCategory.create!(name: "Cash", exclude_from_stats: true)
    ManualAccount.create!(name: "Cash", currency: "EUR").record!(on: Date.new(2026, 10, 6), amount: -30, category: @groceries)
    assert_equal [ "Groceries" ], stats.expenses.map(&:name)

    TransactionCategory.where(name: "Cash").delete_all
    txn(-100, TransactionCategory.create!(name: "Cash", kind: :expense))
    assert_equal [ "Cash", "Groceries" ], stats.expenses.map(&:name)
  end
end
