module Receipts
  # A K Group grocery receipt (K-Citymarket, K-Supermarket, K-Market) as the K-Ruoka app saves
  # it: a PDF of the till receipt's text.
  #
  # After the shop's name and the line with the receipt's number and time come the products, one
  # a line with its price. A line may be followed by its quantity ("0,680 KG  4,19 €/KG") and by
  # a discount ("PLUSSA-ETU  0,52-"). Products bought on a batch offer are indented under the
  # offer's line ("PLUSSA-TASAERÄ 2 KPL/5,00 EUR") and share the discount that follows them, by
  # their prices. The products end at the total (YHTEENSÄ).
  class KRuoka
    TIME_ZONE = "Europe/Helsinki"
    UNITS = { "KPL" => "piece", "KG" => "kg" }.freeze

    STORE = /\A\s*\*(?<store>.+)\*\z/
    HEADER = /\A(?<number>\S+\s+\S+)\s+(?<hour>\d{1,2})\.(?<minute>\d{2})\s+(?<day>\d{1,2})\.(?<month>\d{1,2})\.(?<year>\d{4})\z/
    PRODUCT = /\A(?<indent>\s*)(?<name>\S.*?)\s+(?<amount>\d+,\d{2})(?<minus>-)?\z/
    QUANTITY = /\A\s+(?<quantity>\d+(?:,\d+)?)\s+(?<unit>\p{Lu}+)\s+(?<price>\d+,\d{2})\s*€\/\k<unit>\z/
    BATCH_OFFER = /\A\s*(?:\d+\*)?\S*TASAERÄ\s.+\z/
    DISCOUNT = /ETU|ALENNUS/
    RULE = /\A\s*-+\z/
    TOTAL = /\AYHTEENSÄ\s+(?<total>\d+,\d{2})\z/
    CARD = /\*{4} \*{4} \*{4} (?<card>\d{4})/

    def self.parse_pdf(pdf)
      new(PDF::Reader.new(pdf).pages.map(&:text).join("\n")).parse
    rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError => e
      raise Error, "Not a readable PDF: #{e.message}"
    end

    def initialize(text)
      @rows = text.lines.map(&:rstrip).reject(&:blank?)
    end

    def parse
      store = @rows.first.to_s[STORE, :store] or raise Error, "Not a K-Ruoka receipt: no shop name on the first line"
      header_at = @rows.index { |row| row.match?(HEADER) } or raise Error, "No line with the receipt's number and time"
      total_at = @rows.index { |row| row.match?(TOTAL) } or raise Error, "No total (YHTEENSÄ)"
      header = @rows[header_at].match(HEADER)
      total = decimal(@rows[total_at][TOTAL, :total])
      lines = lines(@rows[(header_at + 1)...total_at])
      paid = lines.sum(BigDecimal(0), &:paid)
      raise Error, "The lines add up to #{paid.to_s("F")}, the receipt's total is #{total.to_s("F")}" if paid != total

      Receipt.new(store: store.squish, number: header[:number].squish, total:, lines:,
                  purchased_at: Time.find_zone(TIME_ZONE).local(*header.values_at(:year, :month, :day, :hour, :minute).map(&:to_i)),
                  card: @rows[total_at..].filter_map { |row| row[CARD, :card] }.first)
    end

    private

    def lines(rows)
      products = []
      batch = nil

      rows.each do |row|
        if row.match?(BATCH_OFFER)
          batch = []
        elsif (quantity = row.match(QUANTITY))
          product = products.last or raise Error, "A quantity before any product: #{row.strip}"
          product.update(quantity: decimal(quantity[:quantity]), unit: UNITS.fetch(quantity[:unit], quantity[:unit].downcase), unit_price: decimal(quantity[:price]))
        elsif (line = row.match(PRODUCT))
          amount = decimal(line[:amount])
          if line[:minus] && line[:name].match?(DISCOUNT)
            spread(amount, batch.presence || [ products.last ].compact, row)
            batch = nil
          else
            amount = -amount if line[:minus]
            batch = nil if line[:indent].empty?
            products << { name: line[:name].squish, quantity: BigDecimal(1), unit: "piece", unit_price: amount, amount:, discount: BigDecimal(0) }
            batch << products.last if batch
          end
        elsif !row.match?(RULE)
          raise Error, "Can't read the line: #{row.strip}"
        end
      end

      products.map { |product| Line.new(**product) }
    end

    # A discount comes off the products it was given for in proportion to their prices; the
    # last one takes what rounding leaves.
    def spread(discount, products, row)
      full = products.sum(BigDecimal(0)) { |product| product[:amount] }
      raise Error, "A discount with nothing to take it off: #{row.strip}" unless full.positive?

      left = discount
      products.each_with_index do |product, index|
        share = index == products.size - 1 ? left : (discount * product[:amount] / full).round(2)
        product[:discount] += share
        left -= share
      end
    end

    def decimal(text) = BigDecimal(text.tr(",", "."))
  end
end
