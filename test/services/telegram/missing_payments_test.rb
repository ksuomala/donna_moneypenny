require "test_helper"

class Telegram::MissingPaymentsTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @user.update!(telegram_chat_id: "111")
    connection = BankConnection.create!(user: @user, session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", currency: "EUR")
    @streaming = @user.subscriptions.create!(name: "Streaming <Co>", counterparty: "Streaming Co", amount: 12.99)
  end

  def paid(counterparty, on)
    @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), occurred_on: Date.iso8601(on), amount: -12.99, currency: "EUR", counterparty_name: counterparty)
  end

  def notice(today) = Telegram::MissingPayments.new(@user, today: Date.iso8601(today))

  test "tells about a payment that hasn't come once, and again only after it was paid and went missing anew" do
    paid("Streaming Co", "2026-10-05")
    @user.subscriptions.create!(name: "Power", counterparty: "Power Oy", amount: 70)
    paid("Power Oy", "2026-11-20")
    @user.subscriptions.create!(name: "Cancelled", counterparty: "Gym", amount: 39, active: false)
    paid("Gym", "2026-06-01")

    TelegramStub.with do |stub|
      notice("2026-11-12").send!
      assert_empty stub.messages, "not a week late yet"

      notice("2026-12-01").send!
      assert_equal "111", stub.messages.sole.chat_id
      assert_equal "<b>An expected payment hasn’t come</b>\nStreaming &lt;Co&gt; · usually 12,99 € · last paid 5 Oct 2026", stub.messages.sole.text
      assert_equal Date.new(2026, 11, 5), @streaming.reload.missing_notified_for

      notice("2026-12-02").send!
      assert_equal 1, stub.messages.size, "told again"

      paid("Streaming Co", "2026-12-03")
      notice("2026-12-20").send!
      assert_equal 1, stub.messages.size

      notice("2027-01-11").send!
      assert_equal 2, stub.messages.size
      assert_includes stub.messages.last.text, "2 expected payments haven’t come"
    end
  end

  test "without a chat nothing is sent or recorded" do
    paid("Streaming Co", "2026-10-05")
    @user.update!(telegram_chat_id: nil)

    TelegramStub.with do |stub|
      assert_empty notice("2026-12-01").send!
      assert_empty stub.messages
    end
    assert_nil @streaming.reload.missing_notified_for
  end

  test "a failed send is told about the next time" do
    paid("Streaming Co", "2026-10-05")

    TelegramStub.with(TelegramStub.new(raises: Telegram::Client::Error.new("down"))) do
      assert_raises(Telegram::Client::Error) { notice("2026-12-01").send! }
    end
    assert_nil @streaming.reload.missing_notified_for
  end
end
