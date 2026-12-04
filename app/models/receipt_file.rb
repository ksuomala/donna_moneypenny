# The file a receipt was sent in as (a PDF or a picture), kept so the receipt can be read again.
class ReceiptFile < ApplicationRecord
  belongs_to :receipt

  validates :content_type, :data, presence: true
end
