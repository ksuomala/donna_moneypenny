# Reads a receipt that was sent in (Receipt#read!): seconds for a K-Ruoka PDF, up to a minute
# when a model reads a picture.
class ReadReceiptJob < ApplicationJob
  queue_as :default

  def perform(receipt_id)
    Receipt.find(receipt_id).read!
  end
end
