module Telegram
  # Reminds a user to record their loans' balances (loans:record_balance): the loans whose
  # balance comes only from recorded balances (bank loans, not the interest-free ones that
  # follow their transactions), not paid off, with none recorded in the last two weeks. At most
  # once in two weeks (users.loan_balances_reminded_on), so loans left as they are come up again
  # a fortnight later. Goes to the user's own chat. Sending and recording happen together, so a
  # failed send reminds the next time.
  class LoanBalanceReminder
    EVERY = 14

    attr_reader :user

    def initialize(user, today: Format.today)
      @user = user
      @today = today
    end

    # The loans to remind about now, with the latest balance recorded for each (nil when none is).
    def due
      reminded_on = user.loan_balances_reminded_on
      return [] if reminded_on && reminded_on > @today - EVERY

      outdated
    end

    def outdated
      user.loans.where(balance_from_transactions: false).order(:name).filter_map do |loan|
        latest = loan.balances.where(on: ..@today).order(:on).last
        next if latest && (latest.balance.zero? || latest.on > @today - EVERY)

        [ loan, latest ]
      end
    end

    # Sends when anything is due and the user has a chat; returns the messages as Telegram
    # describes them.
    def send!
      loans = due
      recipients = Chats.recipients(user)
      return [] if loans.empty? || recipients.empty?

      message = text(loans)
      User.transaction do
        user.update!(loan_balances_reminded_on: @today)
        recipients.map { |recipient| recipient.send_message(message) }
      end
    end

    def text(loans = due)
      title = loans.one? ? "A loan balance to update" : "#{loans.size} loan balances to update"
      lines = loans.map do |loan, latest|
        recorded = latest ? "#{Format.money(latest.balance)} on #{latest.on.strftime("%-d %b %Y")}" : "no balance recorded"
        "• #{Format.escape(loan.name)} · #{recorded}"
      end
      [ Format.bold(title), "None recorded in the last two weeks:", *lines ].join("\n")
    end
  end
end
