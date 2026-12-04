require "test_helper"

class Receipts::ReaderTest < ActiveSupport::TestCase
  def read(client, data = "picture bytes", content_type: "image/jpeg") = Receipts::Reader.new(client:).read(data, content_type:)

  test "sends the picture to Claude and builds the receipt from its answer" do
    client = ReceiptReaderStub.new

    receipt = read(client)

    assert_equal [ "Lidl", "Lidl Suomi Ky Helsinki-Esimerkki", "0123 004567/2", BigDecimal("2.65"), "1234" ],
                 receipt.to_h.values_at(:merchant, :store, :number, :total, :card)
    assert_equal Time.find_zone("Europe/Helsinki").local(2026, 10, 3, 10, 15), receipt.purchased_at
    assert_equal [ [ "Pizza salami", 1, "piece", BigDecimal("1.59"), BigDecimal("1.59"), 0 ],
                   [ "Kurkku Suomi", BigDecimal("0.412"), "kg", BigDecimal("3.29"), BigDecimal("1.36"), BigDecimal("0.3") ] ],
                 receipt.lines.map { it.to_h.values }

    request = client.requests.sole
    assert_equal [ "claude-opus-5-5", :default, [ "server-side-fallback-2026-07-01" ] ], request.values_at(:model, :fallbacks, :betas)
    assert_equal Receipts::Reader::Reading, request[:output_config][:format]
    file, ask = request[:messages].sole[:content]
    assert_equal({ type: "image", source: { type: "base64", media_type: "image/jpeg", data: Base64.strict_encode64("picture bytes") } }, file)
    assert_equal "Read this receipt.", ask[:text]
  end

  test "a PDF goes in as a document, and a receipt without a time is put at noon" do
    client = ReceiptReaderStub.new(ReceiptReaderStub::READING.merge(time: nil, card: nil, number: nil))

    receipt = read(client, "%PDF", content_type: "application/pdf")

    assert_equal "document", client.requests.sole[:messages].sole[:content].first[:type]
    assert_equal [ Time.find_zone("Europe/Helsinki").local(2026, 10, 3, 12), nil, nil ], receipt.to_h.values_at(:purchased_at, :card, :number)
  end

  test "a reading that doesn't add up is asked for once more, told what was wrong" do
    misread = ReceiptReaderStub::READING.merge(total: "2.75")
    client = ReceiptReaderStub.new(misread, ReceiptReaderStub::READING)

    assert_equal BigDecimal("2.65"), read(client).total
    assert_equal 2, client.requests.size
    assert_match "didn't add up (The lines add up to 2.65, the receipt's total is 2.75)", client.requests.last[:messages].sole[:content].last[:text]

    error = assert_raises(Receipts::Mismatch) { read(ReceiptReaderStub.new(misread)) }
    assert_equal "The lines add up to 2.65, the receipt's total is 2.75", error.message
  end

  test "what the model couldn't read is an error with its reason" do
    error = assert_raises(Receipts::Error) { read(ReceiptReaderStub.new(ReceiptReaderStub::READING.merge(problem: "The picture is too small to read the prices"))) }
    assert_equal "The picture is too small to read the prices", error.message
  end

  test "a file of another kind, a cut-off or refused answer, a failed request and numbers that aren't numbers are errors" do
    client = ReceiptReaderStub.new
    assert_raises(Receipts::Error) { read(client, "text", content_type: "text/html") }
    assert_empty client.requests

    assert_raises(Receipts::Error) { read(ReceiptReaderStub.new(stop_reason: :max_tokens)) }
    assert_raises(Receipts::Error) { read(ReceiptReaderStub.new(stop_reason: :refusal)) }
    assert_raises(Receipts::Error) { read(ReceiptReaderStub.new(raises: Anthropic::Errors::APIConnectionError.new(url: URI("https://api.anthropic.com")))) }
    assert_raises(Receipts::Error) { read(ReceiptReaderStub.new(ReceiptReaderStub::READING.merge(total: "about 2"))) }
    assert_raises(Receipts::Error) { read(ReceiptReaderStub.new(ReceiptReaderStub::READING.merge(date: "2 Dec"))) }
  end
end
