module Receipts
  # Reads a receipt of any shop with Claude: the picture or PDF goes in, and the shop, the
  # total and the products come back in a fixed shape (Reading). The sums that check a parsed
  # receipt check this one too (Receipts.verify!); a reading that fails them is asked for once
  # more, told what didn't add up.
  class Reader
    MODEL = ENV.fetch("RECEIPT_MODEL", "claude-opus-5-5")
    MAX_TOKENS = 16_000
    IMAGE_TYPES = %w[image/jpeg image/png image/webp image/gif].freeze
    REQUEST_OPTIONS = { timeout: 300, max_retries: 2 }.freeze
    # A refused request is retried on the model the API picks for it.
    FALLBACK_BETA = "server-side-fallback-2026-07-01".freeze

    PROMPT = <<~PROMPT.freeze
      You read shop receipts (photos, screenshots of a shop's app, PDFs) for a program that
      keeps track of what was bought. Report exactly what is printed.

      Lines
      - One line per product bought, in the receipt's order, with the name as printed.
      - A quantity printed with the product (2 x 0,95, 0,680 kg at 4,19/kg, 6 KPL 2,89 €/KPL)
        gives quantity, unit and unit_price. Without one: quantity 1, unit piece, unit_price
        the line's price. amount is the price printed for the line, before any discount.
      - A discount printed for a product (a line with a negative amount after it, such as a
        loyalty discount) goes in that product's discount, as a positive number. A discount
        given for several products together (a batch offer) is shared between them by price.
      - A deposit (pantti) is a line of its own. Money given back, such as returned bottles,
        is a line with a negative amount.
      - Payment lines, VAT tables, loyalty summaries and totals are not lines.

      Receipt
      - merchant: the chain as people call it, without the branch: K-Citymarket, K-Supermarket,
        Lidl, Prisma, S-market. Exception: every K-Market is its own merchant, so use its full
        name, e.g. K-Market Masala. For a shop that is no chain, the shop's name.
      - store: the shop as the receipt names it, with the branch.
      - total: what was to be paid for the whole receipt. The lines' amounts minus their
        discounts add up to it.
      - Numbers are decimals with a point and no currency: "3.45", "0.680".

      Copy digits with care. Receipt fonts print zero with a slash or a dot inside: that is 0,
      not 8. Never work a number out to make the sums fit; report what is printed.

      If the file is not a receipt, or it is too small, cropped or blurred to read every price
      with certainty, say so in problem (one sentence, e.g. "The picture is too small to read
      the prices: send it as a file, not as a photo") and don't guess. Otherwise problem is null.
    PROMPT

    # The JSON schema the model's answer is constrained to.
    class ReadLine < Anthropic::BaseModel
      required :name, String
      required :quantity, String
      required :unit, Anthropic::EnumOf[:piece, :kg, :l]
      required :unit_price, String
      required :amount, String
      required :discount, String, doc: 'What came off this line, positive; "0" without a discount'
    end

    class Reading < Anthropic::BaseModel
      required :problem, String, nil?: true
      required :merchant, String
      required :store, String
      required :number, String, nil?: true, doc: "The receipt's own number, null when none is printed"
      required :date, String, doc: "The day of the purchase as YYYY-MM-DD"
      required :time, String, nil?: true, doc: "The time of the purchase as HH:MM, null when none is printed"
      required :total, String
      required :card, String, nil?: true, doc: "The last four digits of the card that paid, null without a card"
      required :lines, Anthropic::ArrayOf[ReadLine]
    end

    DEFAULT_CLIENT_FACTORY = -> { Anthropic::Client.new(api_key: BankTransactions::Categorizer::AnthropicBackend.api_key) }
    class_attribute :client_factory, default: DEFAULT_CLIENT_FACTORY

    def initialize(client: self.class.client_factory.call)
      @client = client
    end

    def read(data, content_type:)
      file = file_block(data, content_type)
      attempt(file, "Read this receipt.")
    rescue Mismatch => e
      attempt(file, "Read this receipt. An earlier reading of it didn't add up (#{e.message}), so a digit was misread: " \
                    "go through every price again.")
    end

    private

    def file_block(data, content_type)
      source = { type: "base64", media_type: content_type, data: Base64.strict_encode64(data) }
      if content_type == PDF_TYPE
        { type: "document", source: }
      elsif IMAGE_TYPES.include?(content_type)
        { type: "image", source: }
      else
        raise Error, "Not a PDF or a picture that can be read: #{content_type}"
      end
    end

    def attempt(file, request)
      message = @client.beta.messages.create(
        model: MODEL,
        max_tokens: MAX_TOKENS,
        betas: [ FALLBACK_BETA ],
        fallbacks: :default,
        output_config: { effort: "high", format: Reading },
        system_: [ { type: "text", text: PROMPT } ],
        messages: [ { role: "user", content: [ file, { type: "text", text: request } ] } ],
        request_options: REQUEST_OPTIONS
      )
      reading = message.parsed_output
      raise Error, "The receipt couldn't be read (#{message.stop_reason})" unless message.stop_reason == :end_turn && reading.is_a?(Reading)
      raise Error, reading.problem if reading.problem.present?

      Receipts.verify!(receipt(reading))
    rescue Anthropic::Errors::APIError => e
      raise Error, "The receipt couldn't be read: #{e.message}"
    end

    def receipt(reading)
      Receipt.new(
        merchant: reading.merchant.squish, store: reading.store.squish, number: reading.number&.squish.presence,
        purchased_at: Time.find_zone(TIME_ZONE).strptime("#{reading.date} #{reading.time.presence || "12:00"}", "%Y-%m-%d %H:%M"),
        total: BigDecimal(reading.total), card: reading.card.to_s[/\d{4}\z/],
        lines: reading.lines.map do |line|
          Line.new(name: line.name.squish, quantity: BigDecimal(line.quantity), unit: line.unit.to_s, unit_price: BigDecimal(line.unit_price),
                   amount: BigDecimal(line.amount), discount: BigDecimal(line.discount))
        end
      )
    rescue ArgumentError => e
      raise Error, "The receipt couldn't be read: #{e.message}"
    end
  end
end
