module Telegram
  # Tells a user about their subscriptions whose payment hasn't come (Subscription#status): each
  # missing payment once (subscriptions.missing_notified_for), so a subscription is told about
  # again only after it was paid and went missing anew. Goes to the user's own chat. Sending and
  # recording happen together, so a failed send tells about the same ones the next time.
  class MissingPayments
    attr_reader :user

    def initialize(user, today: Format.today)
      @user = user
      @today = today
    end

    def due
      user.subscriptions.active.order(:name).map { |subscription| subscription.status(@today) }
        .select { |status| status.missing? && status.subscription.missing_notified_for != status.expected_on }
    end

    # Sends when anything is due and the user has a chat; returns the messages as Telegram
    # describes them.
    def send!
      statuses = due
      recipients = Chats.recipients(user)
      return [] if statuses.empty? || recipients.empty?

      message = text(statuses)
      Subscription.transaction do
        statuses.each { |status| status.subscription.update!(missing_notified_for: status.expected_on) }
        recipients.map { |recipient| recipient.send_message(message) }
      end
    end

    def text(statuses = due)
      title = statuses.one? ? "An expected payment hasn’t come" : "#{statuses.size} expected payments haven’t come"
      lines = statuses.map do |status|
        [ Format.escape(status.subscription.name), "usually #{Format.money(status.subscription.amount)}",
          "last paid #{status.last_payment.occurred_on.strftime("%-d %b %Y")}" ].join(" · ")
      end
      [ Format.bold(title), *lines ].join("\n")
    end
  end
end
