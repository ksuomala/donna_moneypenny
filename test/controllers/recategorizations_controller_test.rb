require "test_helper"

class RecategorizationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(@user = users(:one))
    connection = @user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", currency: "EUR")
    @groceries = @user.transaction_categories.create!(name: "Groceries", kind: :expense)
    @eating_out = @user.transaction_categories.create!(name: "Eating out", kind: :expense)
    @today = Time.find_zone("Europe/Helsinki").today
    @transaction = @account.bank_transactions.create!(entry_reference: "a", occurred_on: @today, amount: -12, currency: "EUR",
                                                      counterparty_name: "K-Market", transaction_category: @groceries)
  end

  test "the stats page offers to recategorize each of the user's transactions" do
    get stats_path

    assert_select "table.transactions button[data-action='recategorize#open'][data-recategorize-transaction-param='#{@transaction.id}']" \
                  "[data-recategorize-category-param='#{@groceries.id}'][data-recategorize-summary-param^='K-Market · -12,00 €']", "Recategorize"
    assert_select "dialog form[action='#{recategorizations_path}'] select[name=category_id] option", 3
    assert_select "dialog select option[value='#{@eating_out.id}']", "Eating out"
  end

  test "sub-categories are offered under their parent's name, parents not at all" do
    investment = @user.transaction_categories.create!(name: "Investment", kind: :investment)
    flat = @user.transaction_categories.create!(name: "Apartment A", kind: :investment, parent: investment)

    get stats_path

    assert_select "dialog select option[value='#{flat.id}']", "Investment › Apartment A"
    assert_select "dialog select option[value='#{investment.id}']", 0
  end

  test "moves a transaction to another category and returns to the page it came from" do
    post recategorizations_path, params: { transaction_id: @transaction.id, category_id: @eating_out.id },
                                 headers: { "HTTP_REFERER" => stats_url(month: "2026-01") }

    assert_redirected_to stats_url(month: "2026-01")
    assert_equal @eating_out, @transaction.reload.transaction_category
    assert_equal "Moved to Eating out.", flash[:notice]
  end

  test "categorizes an uncategorized transaction" do
    @transaction.update!(transaction_category: nil)

    post recategorizations_path, params: { transaction_id: @transaction.id, category_id: @groceries.id }

    assert_redirected_to stats_path
    assert_equal @groceries, @transaction.reload.transaction_category
  end

  test "a category with sub-categories or another user's is refused" do
    theirs = users(:two).transaction_categories.create!(name: "Theirs", kind: :expense)

    post recategorizations_path, params: { transaction_id: @transaction.id, category_id: theirs.id }

    assert_redirected_to stats_path
    assert_match(/not moved/, flash[:alert])
    assert_equal @groceries, @transaction.reload.transaction_category
  end

  test "another user's transaction is left alone" do
    sign_in_as(other = users(:two))
    mine = other.transaction_categories.create!(name: "Mine", kind: :expense)

    post recategorizations_path, params: { transaction_id: @transaction.id, category_id: mine.id }

    assert_equal "Transaction not moved.", flash[:alert]
    assert_equal @groceries, @transaction.reload.transaction_category
  end

  test "a household member's rows have no button" do
    household = Household.create!(name: "Us")
    other = users(:two)
    [ @user, other ].each { |u| u.update!(household: household) }
    their_account = other.bank_connections.create!(session_id: "s2", aspsp_name: "Revolut", aspsp_country: "LT", valid_until: 1.month.from_now)
      .bank_accounts.create!(uid: "acc-2", currency: "EUR")
    their_account.bank_transactions.create!(entry_reference: "t", occurred_on: @today, amount: -5, currency: "EUR",
                                            transaction_category: other.transaction_categories.create!(name: "Groceries", kind: :expense))

    get stats_path(scope: "household")

    assert_select "table.transactions tbody tr", 2
    assert_select "table.transactions button[data-action='recategorize#open']", 1
  end

  test "requires signing in" do
    sign_out

    post recategorizations_path, params: { transaction_id: @transaction.id, category_id: @eating_out.id }

    assert_redirected_to new_session_path
    assert_equal @groceries, @transaction.reload.transaction_category
  end
end
