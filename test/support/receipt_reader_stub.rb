# A stand-in for Anthropic::Client in receipt tests: answers every request with the next of the
# given readings (hashes shaped like Receipts::Reader::Reading; the last one repeats) and
# records the requests.
class ReceiptReaderStub
  Message = Struct.new(:stop_reason, :parsed_output)

  # A small Lidl receipt that adds up: two products, one with a quantity and a discount.
  READING = {
    problem: nil, merchant: "Lidl", store: "Lidl Suomi Ky Helsinki-Esimerkki", number: "0123 004567/2", date: "2026-10-03", time: "10:15",
    total: "2.65", card: "1234",
    lines: [ { name: "Pizza salami", quantity: "1", unit: "piece", unit_price: "1.59", amount: "1.59", discount: "0" },
             { name: "Kurkku Suomi", quantity: "0.412", unit: "kg", unit_price: "3.29", amount: "1.36", discount: "0.30" } ]
  }.freeze

  attr_reader :requests

  def initialize(*readings, stop_reason: :end_turn, raises: nil)
    @readings = readings.presence || [ READING ]
    @stop_reason = stop_reason
    @raises = raises
    @requests = []
  end

  def beta = self
  def messages = self

  def create(**params)
    @requests << params
    raise @raises if @raises

    reading = @readings.size > 1 ? @readings.shift : @readings.first
    Message.new(@stop_reason, Anthropic::Internal::Type::Converter.coerce(Receipts::Reader::Reading, reading))
  end

  def self.with(stub = new)
    original = Receipts::Reader.client_factory
    Receipts::Reader.client_factory = -> { stub }
    yield stub
  ensure
    Receipts::Reader.client_factory = original
  end
end
