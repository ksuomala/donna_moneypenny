module Api
  # Shop receipts: a file sent in (a PDF or a picture) is read in the background into its
  # merchant, total and the products bought, and linked to the payment once that is booked.
  class ReceiptsController < BaseController
    MAX_SIZE = 10.megabytes

    # The latest receipts, newest first, without their lines.
    def index
      receipts = Current.user.receipts.includes(:merchant, :bank_transactions).order(id: :desc).limit(params.fetch(:limit, 20).to_i.clamp(1, 100))
      render json: { receipts: receipts.map { |receipt| receipt_json(receipt) } }
    end

    def show
      receipt = Current.user.receipts.find(params[:id])
      render json: receipt_json(receipt).merge(lines: receipt.purchases.map { |purchase| purchase_json(purchase) })
    end

    # Takes the file as multipart `file`. Answers 202 while the receipt is being read: ask for
    # it again (show) until its status is no longer "reading".
    def create
      file = params.require(:file)
      raise ArgumentError, "file has to be the receipt's file, sent as multipart form data" unless file.respond_to?(:read)

      data = file.read
      raise ArgumentError, "The file is empty or over 10 MB" if data.empty? || data.bytesize > MAX_SIZE

      receipt = Receipt.receive!(data, user: Current.user, filename: file.original_filename)
      render json: receipt_json(receipt).merge(lines: receipt.purchases.map { |purchase| purchase_json(purchase) }),
             status: receipt.reading? ? :accepted : :ok
    end

    private

    def receipt_json(receipt)
      { id: receipt.id, status: receipt.status, error: receipt.error, merchant: receipt.merchant&.name, store: receipt.store,
        number: receipt.number, purchased_at: receipt.purchased_at, total: receipt.total, card: receipt.card,
        transactions: receipt.bank_transactions.map { |transaction| transaction_json(transaction) } }
    end

    def purchase_json(purchase)
      { product_id: purchase.product_id, name: purchase.name, quantity: purchase.quantity, unit: purchase.unit,
        unit_price: purchase.unit_price, amount: purchase.amount, discount: purchase.discount, paid: purchase.paid }
    end
  end
end
