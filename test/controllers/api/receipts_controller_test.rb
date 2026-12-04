require "test_helper"

class Api::ReceiptsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @user = users(:one)
    @headers = api_headers(@user)
  end

  def upload(name = "receipts/k_ruoka.pdf", type = "application/pdf") = fixture_file_upload(name, type)

  test "requires a token" do
    post api_receipts_path, params: { file: upload }
    assert_response :unauthorized
  end

  test "takes a receipt's file, reads it in the background and shows what was bought" do
    perform_enqueued_jobs(only: ReadReceiptJob) do
      post api_receipts_path, params: { file: upload }, headers: @headers
    end

    assert_response :accepted
    body = response.parsed_body
    assert_equal "reading", body["status"]

    get api_receipt_path(body["id"]), headers: @headers
    assert_response :ok
    receipt = response.parsed_body
    assert_equal [ "stored", "K-Supermarket", "K-Supermarket Esimerkki", "26.56", [] ], receipt.values_at("status", "merchant", "store", "total", "transactions")
    assert_equal({ "name" => "Voi 200g", "quantity" => "4.0", "unit" => "piece", "unit_price" => "2.89", "amount" => "11.56", "discount" => "1.56", "paid" => "10.0" },
                 receipt["lines"].find { it["name"] == "Voi 200g" }.except("product_id"))
  end

  test "the same file sent again answers with the receipt already stored" do
    perform_enqueued_jobs { post api_receipts_path, params: { file: upload }, headers: @headers }
    first = response.parsed_body["id"]

    post api_receipts_path, params: { file: upload }, headers: @headers

    assert_response :ok
    assert_equal [ first, "stored", 9 ], response.parsed_body.values_at("id", "status").push(response.parsed_body["lines"].size)
  end

  test "a file that isn't a receipt is refused, and a missing file is a bad request" do
    post api_receipts_path, params: { file: upload("receipts/k_ruoka.txt", "text/plain") }, headers: @headers
    assert_response :unprocessable_entity
    assert_match "A receipt is a PDF or a picture", response.parsed_body["error"]

    post api_receipts_path, params: { file: "just text" }, headers: @headers
    assert_response :unprocessable_entity

    post api_receipts_path, headers: @headers
    assert_response :bad_request
  end

  test "lists the user's receipts, newest first, and never another user's" do
    mine = @user.receipts.create!(checksum: "a", status: :failed, error: "The picture is too small to read the prices")
    theirs = users(:two).receipts.create!(checksum: "b")

    get api_receipts_path, headers: @headers
    assert_equal [ [ mine.id, "failed", "The picture is too small to read the prices" ] ], response.parsed_body["receipts"].map { it.values_at("id", "status", "error") }

    get api_receipt_path(theirs), headers: @headers
    assert_response :not_found
  end
end
