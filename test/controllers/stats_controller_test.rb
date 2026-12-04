require "test_helper"

class StatsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(@user = users(:one))
    connection = @user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", name: "Käyttötili", currency: "EUR")
    @groceries = @user.transaction_categories.create!(name: "Groceries", kind: :expense)
    @today = Time.find_zone("Europe/Helsinki").today
  end

  def txn(amount, date)
    @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), occurred_on: date, amount: amount,
                                       currency: "EUR", transaction_category: @groceries)
  end

  test "requires signing in" do
    sign_out
    get stats_path
    assert_redirected_to new_session_path
  end

  test "shows only the signed-in user's data" do
    txn(-42.5, @today)
    loan = @user.loans.create!(name: "Mortgage", creditor: "Nordea")
    loan.balances.create!(on: @today, balance: 1000)
    @account.balances.create!(on: @today, booked: 500)

    sign_in_as(users(:two))
    get stats_path

    assert_response :success
    assert_select ".bar-row", 0
    assert_select "table.loans", 0
    assert_select "table.accounts", 0
  end

  test "defaults to this month" do
    txn(-42.5, @today)
    txn(-99, @today.prev_month.end_of_month)

    get stats_path

    assert_response :success
    assert_select ".chip-active", "This month"
    assert_select ".bar-row", 1
    assert_select ".bar-value", "42,50 €"
    assert_select "svg.pie path.pie-slice", 1
  end

  test "each category row expands into its transactions" do
    txn(-12, @today).update!(counterparty_name: "K-Market")
    txn(-30, @today)

    get stats_path

    assert_select "details.bar-details summary.bar-row", 1
    assert_select ".bar-label", text: /Groceries · 2/
    assert_select "details.bar-details table.transactions tbody tr", 2
    assert_select "table.transactions tbody tr:first-child td:first-child", @today.strftime("%-d %b")
    assert_select "table.transactions tbody tr:first-child td.number", "-30,00 €"
    assert_select "table.transactions td", "K-Market"
  end

  test "amounts can be shown in Danish kroner at today's ECB rate, remembered for the next page" do
    ExchangeRate.create!(currency: "DKK", on: Date.current, rate: "7.4600")
    txn(-10, @today)
    @account.balances.create!(on: @today, booked: 100)

    get stats_path(currency: "DKK")

    assert_response :success
    assert_select ".currency-filter .chip-active", "DKK"
    assert_select ".rate-note", /1 € = 7,4600 kr\./
    assert_select ".bar-value", "74,60 kr."
    assert_select "table.accounts td.number", text: "746,00 kr.", minimum: 1

    get stats_path
    assert_select ".bar-value", "74,60 kr."

    get stats_path(currency: "EUR")
    assert_select ".bar-value", "10,00 €"
  end

  test "an unknown currency or one without a rate falls back to euros" do
    txn(-10, @today)

    get stats_path(currency: "XXX")
    assert_select ".bar-value", "10,00 €"

    get stats_path(currency: "DKK")
    assert_response :success
    assert_select ".currency-filter .chip-active", "EUR"
    assert_select ".bar-value", "10,00 €"
  end

  test "members of a household can switch between their own and the combined stats" do
    get stats_path
    assert_select ".scope-filter", 0

    household = Household.create!(name: "Us")
    other = users(:two)
    [ @user, other ].each { |u| u.update!(household: household) }
    other.household_aliases.create!(name: "User Two")
    their_account = other.bank_connections.create!(session_id: "s2", aspsp_name: "Revolut", aspsp_country: "LT", valid_until: 1.month.from_now)
      .bank_accounts.create!(uid: "acc-2", currency: "EUR")
    their_account.bank_transactions.create!(entry_reference: "t", occurred_on: @today, amount: -5, currency: "EUR",
                                            transaction_category: other.transaction_categories.create!(name: "Groceries", kind: :expense))
    txn(-10, @today)
    txn(-500, @today).update!(counterparty_name: "USER TWO")

    get stats_path(scope: "household")
    assert_select ".scope-filter .chip-active", "Us"
    assert_select ".bar-value", "15,00 €"
    assert_select ".scope-filter .rate-note", /between members, left out: 500,00 €/

    get stats_path
    assert_select ".bar-value", "15,00 €"

    get stats_path(scope: "me")
    assert_select ".scope-filter .chip-active", "Me"
    assert_select ".bar-value", "510,00 €"
  end

  test "quick filter for this year" do
    txn(-10, @today.beginning_of_year)
    txn(-20, @today)

    get stats_path(period: "year")

    assert_select ".chip-active", "This year"
    assert_select ".bar-value", "30,00 €"
  end

  test "custom timeline" do
    txn(-10, Date.new(2026, 1, 15))
    txn(-20, Date.new(2026, 3, 1))

    get stats_path(from: "2026-01-01", to: "2026-02-28")

    assert_select ".period-filters .chip-active", 0
    assert_select ".bar-value", "10,00 €"
    assert_select "input[name=from][value='2026-01-01']"
  end

  test "pie folds the smallest categories into Other past nine" do
    10.times do |i|
      category = @user.transaction_categories.create!(name: "Category #{i}", kind: :expense)
      @account.bank_transactions.create!(entry_reference: "r#{i}", occurred_on: @today, amount: -(i + 1),
                                         currency: "EUR", transaction_category: category)
    end

    get stats_path

    assert_select ".bar-row", 10
    assert_select "svg.pie path.pie-slice", 9
    assert_select ".legend li", text: /Other\s+3,00 €/
  end

  test "month tabs for the past 12 months" do
    month = @today.beginning_of_month.months_ago(11)
    txn(-10, month)
    txn(-20, month.next_month)

    get stats_path(month: month.strftime("%Y-%m"))

    assert_select ".month-tab", 12
    assert_select ".month-tab:first-child", month.strftime("%b %y")
    assert_select ".month-tab:last-child", @today.strftime("%b %y")
    assert_select ".month-tab-active", month.strftime("%b %y")
    assert_select ".period-filters .chip-active", 0
    assert_select ".bar-value", "10,00 €"
  end

  test "the current month's tab is active by default" do
    get stats_path

    assert_select ".month-tab-active", @today.strftime("%b %y")
  end

  test "shows net worth as assets minus loan and card balances with a refresh button" do
    @account.balances.create!(on: @today, booked: 100)
    cash = ManualAccount.create!(user: @user, name: "Cash", currency: "EUR")
    cash.record_balance!(on: @today, balance: 300)
    loan = @user.loans.create!(name: "Mortgage", creditor: "Nordea")
    loan.balances.create!(on: @today, balance: 200)
    card = CreditCard.create!(bank_connection: @account.bank_connection, uid: "card", currency: "EUR")
    card.balances.create!(on: @today, booked: -50)

    get stats_path

    assert_response :success
    assert_select ".stat-tile", text: /Estimated net worth\s+150,00 €/
    assert_select "form[action='#{balance_refreshes_path}'] button", "Refresh bank balances"
    assert_select "[role=tablist] [role=tab]", 6
    assert_select "[role=tab]", "Overview"
    assert_select "[role=tab]", "Investments"
    assert_select "[role=tab]", "Subscriptions"
    assert_select "[role=tab]", "Net worth"
    assert_select "#stats-overview .stat-tiles .stat-tile", 6
    assert_select "#stats-overview [role=group][aria-label='Chart view'] button", 2
    assert_select "#stats-net-worth .stat-tiles", 0
    assert_select "#stats-net-worth table.accounts tfoot td:last-child", "–"
    assert_select "#stats-net-worth table.loans"
    assert_select "[role=tabpanel][data-tab='net-worth'] svg.net-worth-chart"
    assert_select "[role=tabpanel][data-tab='net-worth'] .net-worth-change", 4
  end

  test "refreshing bank balances is offered only on a period that includes today" do
    get stats_path(month: @today.prev_month.strftime("%Y-%m"))

    assert_select "form[action='#{balance_refreshes_path}']", 0
  end

  test "steps to the previous and next period" do
    get stats_path

    assert_select "a.period-step[href='#{stats_path(month: @today.prev_month.strftime("%Y-%m"))}']"
    assert_select ".period-step-disabled"

    get stats_path(from: "2026-01-01", to: "2026-01-10")

    assert_select "a.period-step[href='#{stats_path(from: "2025-12-22", to: "2025-12-31")}']"
    assert_select "a.period-step[href='#{stats_path(from: "2026-01-11", to: "2026-01-20")}']"
  end

  test "income and expenses compare with the previous period; net is signed" do
    txn(-10, @today.prev_month.beginning_of_month)
    txn(-20, @today.beginning_of_month)

    get stats_path

    assert_select ".stat-tile .trend-worse", "▲ 100 % vs #{@today.prev_month.strftime("%b")}"
    assert_select ".stat-tile strong.amount-negative", "−20,00 €"
  end

  test "cashflow and debt payments count what moved on the loans" do
    loans = @user.transaction_categories.create!(name: "Loans", exclude_from_stats: true)
    loan = @user.loans.create!(name: "Car loan", creditor: "Nordea Rahoitus")
    txn(-100, @today)
    [ [ "paid", -250 ], [ "taken", 900 ] ].each do |ref, amount|
      @account.bank_transactions.create!(entry_reference: ref, occurred_on: @today, amount:, currency: "EUR", loan:, transaction_category: loans)
    end

    get stats_path

    assert_select ".stat-tile", text: /Cashflow\s+−350,00 €\s+net − 250,00 € paid on loans/
    assert_select ".stat-tile", text: /Debt payments\s+\+650,00 €\s+taken 900,00 € − paid 250,00 €/
    assert_select ".stat-tile strong.amount-negative", "+650,00 €"
    assert_select ".stat-tile", text: /Debt reduced\s+unknown\s+1 debt without a current balance/
  end

  test "debt reduced shows how far the balances fell and the interest in the payments" do
    loans = @user.transaction_categories.create!(name: "Loans", exclude_from_stats: true)
    loan = @user.loans.create!(name: "Car loan", creditor: "Nordea Rahoitus")
    month = @today.beginning_of_month
    loan.balances.create!(on: month - 1, balance: 10_000)
    @account.bank_transactions.create!(entry_reference: "paid", occurred_on: month, amount: -250, currency: "EUR", loan:, transaction_category: loans)
    loan.balances.create!(on: month, balance: 9_800)

    get stats_path

    assert_select ".stat-tile", text: /Debt payments\s+−250,00 €/
    assert_select ".stat-tile", text: /Debt reduced\s+\+200,00 €\s+50,00 € interest and fees/
    assert_select ".stat-tile strong.amount-positive", "+200,00 €"
  end

  test "the assets tab lists what is held at the latest price, with forms to add and log" do
    get stats_path
    assert_select "#stats-assets p.muted", "No assets."
    assert_select "#stats-assets form[action='#{assets_path}'] select[name='asset[price_source]'] option", 2
    assert_select "#stats-assets form[action='#{asset_records_path}']", 0
    assert_select "#stats-assets svg", 0

    zone = Time.find_zone("Europe/Helsinki")
    bitcoin = @user.assets.create!(name: "Bitcoin", price_source: "coingecko", price_source_params: { "coin" => "bitcoin" })
    bitcoin.record!(at: zone.local(2026, 3, 1), quantity: "0.5")
    bitcoin.prices.create!(at: zone.local(2026, 3, 2, 14, 5), price: 60_000, source: "market")
    @user.assets.create!(name: "Car").record!(at: zone.local(2026, 3, 1), quantity: 1)
    users(:two).assets.create!(name: "Boat").record!(at: zone.local(2026, 3, 1), quantity: 1, price: 5_000)

    get stats_path

    assert_select "[role=tab]", "Assets"
    assert_select "#stats-assets h2", text: /Assets\s+30 000,00 €/
    assert_select "#stats-assets table.assets tbody tr", 2
    assert_select "#stats-assets table.assets tbody tr", text: /Bitcoin\s+CoinGecko\s+0,5\s+60 000,00 €\s+2 Mar 2026 14:05\s+30 000,00 €\s+Remove/
    assert_select "#stats-assets table.assets tbody tr", text: /Car\s+1\s+no price\s+–\s+unknown/
    assert_select "#stats-assets table.assets tfoot tr", text: /Total\s+30 000,00 €/
    assert_select "#stats-assets form[action='#{asset_path(bitcoin)}'] button", "Remove"
    assert_select "#stats-assets form[action='#{asset_records_path}'] select[name=asset_id] option", 2
    assert_select "#stats-net-worth .stat-tile strong", "30 000,00 €"
  end

  test "the loans show the interest paid by their rates and by the payments, each on its own" do
    loans = @user.transaction_categories.create!(name: "Loans", exclude_from_stats: true)
    loan = @user.loans.create!(name: "Car loan", creditor: "Nordea Rahoitus")
    month = Date.new(2026, 10, 1)
    loan.balances.create!(on: month - 1, balance: 10_000)
    @account.bank_transactions.create!(entry_reference: "paid", occurred_on: month, amount: -250, currency: "EUR", loan:, transaction_category: loans)

    get stats_path(month: "2026-10")

    assert_select "#stats-net-worth .loan-interest .stat-tile", text: /estimated from the rates\s+unknown\s+1 loan without a rate or a balance/
    assert_select "#stats-net-worth .loan-interest .stat-tile", text: /from the payments and balances\s+unknown\s+1 loan without a current balance/

    loan.update!(interest_rate: 3.65)
    loan.balances.create!(on: month.end_of_month, balance: 9_800)
    get stats_path(month: "2026-10")

    assert_select "#stats-net-worth .loan-interest .stat-tile", text: /estimated from the rates\s+30,69 €\s*\z/
    assert_select "#stats-net-worth .loan-interest .stat-tile", text: /from the payments and balances\s+50,00 €\s*\z/
    assert_select "table.loans tbody th", text: /Car loan\s+Nordea Rahoitus · 3,65 %/
  end

  test "the assets tab charts what the assets were worth at each month's end and today" do
    @user.assets.create!(name: "Car").record!(at: @today.months_ago(3).in_time_zone("Europe/Helsinki"), quantity: 1, price: 12_000)

    get stats_path

    assert_select "#stats-assets svg.net-worth-chart[aria-label='Value of the assets over time'] circle", 4
    assert_select "#stats-assets svg circle title", text: /#{I18n.l(@today, format: :long)}: 12 000,00 €/
  end

  test "the prediction tab shows where the net worth is heading and how the debts are paid" do
    salary = @user.transaction_categories.create!(name: "Salary", kind: :income)
    month = @today.beginning_of_month
    @account.balances.create!(on: @today, booked: 10_000)
    [ 1, 2, 3 ].each { |ago| @account.bank_transactions.create!(entry_reference: "pay#{ago}", occurred_on: month.months_ago(ago), amount: 2_000, currency: "EUR", transaction_category: salary) }
    @user.loans.create!(name: "Car loan", creditor: "Nordea Rahoitus", interest_rate: 12, monthly_goal: 600).balances.create!(on: @today, balance: 1_000)

    get stats_path

    assert_select "[role=tab]", "Prediction"
    assert_select "#stats-prediction .chip-active", "3 months"
    assert_select "#stats-prediction .loans-summary", /Net\s+\+2 000,00 €\s+a month\s+\(from \+2 000,00 € to \+2 000,00 €\)\s+· interest\s+10,00 €\s+a month now/
    assert_select "#stats-prediction .stat-tile", 7
    assert_select "#stats-prediction .stat-tile", text: /3 months\s+14 985,90 €\s+\+5 985,90 €/
    assert_select "#stats-prediction svg.net-worth-chart polygon.prediction-band"
    assert_select "#stats-prediction svg.net-worth-chart circle", 8
    assert_select "#stats-prediction table.prediction-debts tbody tr", text: /Car loan\s+Nordea Rahoitus\s+1 000,00 €\s+12 %\s+600,00 € goal\s+#{month.months_since(2).strftime("%b %Y")}/

    get stats_path(basis: 12)
    assert_select "#stats-prediction .chip-active", "12 months"
    assert_select "#stats-prediction .loans-summary", /Net\s+\+500,00 €/
  end

  test "debt payoff lists the loans being paid off, each expanding into its chart and payments" do
    get stats_path
    assert_select ".debt-payoff", 0

    month = @today.beginning_of_month
    loan = @user.loans.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true, paying_off: true)
    loan.balances.create!(on: month.months_ago(4), balance: 900)
    @account.bank_transactions.create!(entry_reference: "p", occurred_on: month.months_ago(1), amount: -300, currency: "EUR", loan:)
    @user.loans.create!(name: "Mortgage", creditor: "Nordea").balances.create!(on: month.months_ago(4), balance: 250_000)

    get stats_path

    assert_select "#stats-overview .debt-payoff h2", /Debt payoff\s+600,00 €/
    assert_select ".debt-payoff .loans-summary", /Shrinking by\s+100,00 €\s+a month · debt-free in\s+#{month.months_since(5).strftime("%B %Y")}/
    assert_select ".debt-payoff details.bar-details", 1
    assert_select ".debt-payoff summary .bar-label", "Loan from a friend · until #{month.months_since(5).strftime("%b %Y")}"
    assert_select ".debt-payoff > .chart-scroll svg.net-worth-chart[aria-label='Debt being paid off over time']"
    assert_select ".debt-payoff .debt-details svg.net-worth-chart"
    assert_select ".debt-payoff .debt-details table.transactions tbody tr", 1
    assert_select ".debt-payoff .debt-details p", /Friend\s+· shrank by 100,00 € a month over the last three months/

    loan.update!(balance_from_transactions: false)
    loan.balances.create!(on: month.months_ago(1), balance: 750)
    get stats_path

    assert_select ".debt-payoff .debt-details p", /shrank by .* a month between the balances of #{month.months_ago(4).strftime("%-d %b %Y")} and #{month.months_ago(1).strftime("%-d %b %Y")}/
  end

  test "the investments tab shows each investment after the payments on the loan taken for it" do
    investment = @user.transaction_categories.create!(name: "Investment", kind: :investment)
    flat = @user.transaction_categories.create!(name: "Apartment A", kind: :investment, parent: investment)
    loans = @user.transaction_categories.create!(name: "Loans", exclude_from_stats: true)
    loan = @user.loans.create!(name: "Investment loan", creditor: "Nordea")
    loan.finance!([ flat ])
    [ [ 700, flat, nil ], [ -280, flat, nil ], [ -500, loans, loan ] ].each_with_index do |(amount, category, linked), i|
      @account.bank_transactions.create!(entry_reference: "i#{i}", occurred_on: @today, amount:, currency: "EUR", transaction_category: category, loan: linked)
    end

    get stats_path

    assert_select "#stats-investments h2", /Investments\s+−80,00 €/
    assert_select "#stats-investments table.investments tbody tr", 1
    assert_select "#stats-investments table.investments tbody th", /Apartment A\s+Investment loan/
    assert_select "#stats-investments table.investments tbody td", "+420,00 €"
    assert_select "#stats-investments table.investments tbody td.amount-negative", "−80,00 €"
  end

  test "the subscriptions tab shows what each one costs, when it was last paid and which are missing" do
    get stats_path
    assert_select "#stats-subscriptions p", "No subscriptions."

    @user.subscriptions.create!(name: "Streaming", counterparty: "Streaming Co", amount: 12.99)
    @user.subscriptions.create!(name: "Power", counterparty: "Power Oy", amount: 70)
    @user.subscriptions.create!(name: "Gym", counterparty: "Gym", amount: 39, active: false)
    [ [ "Streaming Co", @today - 3, -13.99 ], [ "Power Oy", @today.months_ago(3), -64.5 ] ].each_with_index do |(counterparty, on, amount), i|
      @account.bank_transactions.create!(entry_reference: "s#{i}", occurred_on: on, amount:, currency: "EUR", counterparty_name: counterparty)
    end

    get stats_path

    assert_select "#stats-subscriptions h2", /Subscriptions\s+82,99 € a month/
    assert_select "#stats-subscriptions .loans-summary", "1 payment missing"
    assert_select "#stats-subscriptions table.subscriptions tbody tr", 2
    assert_select "#stats-subscriptions table.subscriptions td", "13,99 €"
    assert_select "#stats-subscriptions table.subscriptions td .amount-negative", /missing since/
  end

  test "loans are listed below income and expenses" do
    loan = @user.loans.create!(name: "Mortgage", creditor: "Nordea")
    loan.balances.create!(on: @today.beginning_of_month - 1, balance: 250_000)
    loan.balances.create!(on: @today, balance: 249_200)

    get stats_path

    assert_select "table.loans tbody tr", 1
    assert_select "table.loans td", "249 200,00 €"
    assert_select "table.loans td", "−800,00 €"
  end

  test "loans table totals what was taken and paid" do
    loan = @user.loans.create!(name: "Car loan", creditor: "Nordea Rahoitus")
    @account.bank_transactions.create!(entry_reference: "taken", occurred_on: @today, amount: 12_000, currency: "EUR", loan:)
    @account.bank_transactions.create!(entry_reference: "paid", occurred_on: @today, amount: -250, currency: "EUR", loan:)

    get stats_path

    assert_select "table.loans tfoot td", "12 000,00 €"
    assert_select "table.loans tfoot td", "250,00 €"
    assert_select ".loans-summary", "Taken 12 000,00 € · Paid 250,00 €"
  end

  test "accounts and credit cards are shown with their balances" do
    @account.balances.create!(on: @today.beginning_of_month - 1, booked: 1000)
    @account.balances.create!(on: @today, booked: 1234.56)
    card = CreditCard.create!(bank_connection: @account.bank_connection, uid: "card", name: "Credit Card", currency: "EUR",
                              raw: { "credit_limit" => { "amount" => "5000" } })
    card.balances.create!(on: @today, booked: -2345.67)

    get stats_path

    assert_select "table.accounts tbody tr", 1
    assert_select "table.accounts td", "1 234,56 €"
    assert_select "table.accounts tbody td", "+234,56 €"
    assert_select "#stats-net-worth table.accounts tfoot td:last-child", "+234,56 €"
    assert_select "table.loans tbody th", text: /Credit Card Nordea · limit 5 000,00 €/
    assert_select "table.loans td", "2 345,67 €"
  end
end
