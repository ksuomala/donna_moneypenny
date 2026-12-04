require "test_helper"

class Telegram::LoanBalanceReminderTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @user.update!(telegram_chat_id: "111")
    @car = @user.loans.create!(name: "Car <loan>", creditor: "Nordea Rahoitus")
    @car.balances.create!(on: Date.new(2026, 11, 1), balance: 9_000)
  end

  def reminder(today) = Telegram::LoanBalanceReminder.new(@user, today: Date.iso8601(today))

  test "reminds about the loans with no balance recorded in two weeks, at most once a fortnight" do
    @user.loans.create!(name: "Mortgage", creditor: "Nordea")
    @user.loans.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true).balances.create!(on: Date.new(2026, 6, 1), balance: 1_000)
    @user.loans.create!(name: "Paid off", creditor: "Nordea").balances.create!(on: Date.new(2026, 6, 1), balance: 0)
    users(:two).loans.create!(name: "Theirs", creditor: "Nordea")
    @user.loans.create!(name: "Personal loan", creditor: "Nordea").balances.create!(on: Date.new(2026, 11, 10), balance: 500)

    TelegramStub.with do |stub|
      reminder("2026-11-14").send!
      assert_equal "<b>A loan balance to update</b>\nNone recorded in the last two weeks:\n• Mortgage · no balance recorded", stub.messages.sole.text

      @user.update!(loan_balances_reminded_on: nil)
      reminder("2026-11-15").send!
      assert_equal "111", stub.messages.last.chat_id
      assert_equal "<b>2 loan balances to update</b>\nNone recorded in the last two weeks:\n" \
                   "• Car &lt;loan&gt; · 9 000,00 € on 1 Nov 2026\n• Mortgage · no balance recorded", stub.messages.last.text
      assert_equal Date.new(2026, 11, 15), @user.reload.loan_balances_reminded_on

      reminder("2026-11-28").send!
      assert_equal 2, stub.messages.size, "reminded again within the fortnight"

      reminder("2026-11-29").send!
      assert_equal 3, stub.messages.size
      assert_includes stub.messages.last.text, "3 loan balances to update"
    end
  end

  test "a balance recorded since puts the reminder off for two weeks from it" do
    @user.update!(loan_balances_reminded_on: Date.new(2026, 11, 15))
    @car.balances.create!(on: Date.new(2026, 11, 20), balance: 8_800)

    TelegramStub.with do |stub|
      reminder("2026-12-03").send!
      assert_empty stub.messages

      reminder("2026-12-04").send!
      assert_includes stub.messages.sole.text, "8 800,00 € on 20 Nov 2026"
    end
  end

  test "without a chat nothing is sent or recorded" do
    @user.update!(telegram_chat_id: nil)

    TelegramStub.with do |stub|
      assert_empty reminder("2026-12-01").send!
      assert_empty stub.messages
    end
    assert_nil @user.reload.loan_balances_reminded_on
  end

  test "a failed send reminds the next time" do
    TelegramStub.with(TelegramStub.new(raises: Telegram::Client::Error.new("down"))) do
      assert_raises(Telegram::Client::Error) { reminder("2026-12-01").send! }
    end
    assert_nil @user.reload.loan_balances_reminded_on
  end
end
