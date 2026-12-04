# A shop receipt someone sent in. It starts as its file (upload), is read in the background
# (ReadReceiptJob, Receipts.read) into its merchant, total and purchases, and is then linked to
# the bank transaction that paid for it once that is booked.
#
# reading: sent in, not read yet. stored: read, with its purchases. failed: the file couldn't be
# read (error says why; sending the file again reads it again). duplicate: another file of a
# receipt already stored.
class Receipt < ApplicationRecord
  include OwnedByUser

  TYPES = [ Receipts::PDF_TYPE, *Receipts::Reader::IMAGE_TYPES ].freeze
  # A card payment is booked on the day or a few days after it.
  MATCH_DAYS = 4

  belongs_to :merchant, optional: true
  has_one :upload, class_name: "ReceiptFile", dependent: :destroy
  has_many :purchases, -> { order(:position) }, dependent: :destroy
  has_many :bank_transactions, dependent: :nullify

  enum :status, { reading: "reading", stored: "stored", failed: "failed", duplicate: "duplicate" }

  # Takes in a receipt's file for the user and has it read. The same file sent again gives the
  # receipt it already is, read once more only when it had failed.
  def self.receive!(data, user:, filename: nil)
    content_type = Marcel::MimeType.for(StringIO.new(data))
    raise ArgumentError, "A receipt is a PDF or a picture (JPEG, PNG, WebP), not #{content_type}" unless TYPES.include?(content_type)

    checksum = Digest::SHA256.hexdigest(data)
    receipt = where(user:).find_by(checksum:)
    return receipt if receipt && !receipt.failed?

    receipt ||= create!(user:, checksum:, upload: ReceiptFile.new(filename:, content_type:, data:))
    receipt.update!(status: :reading, error: nil)
    ReadReceiptJob.perform_later(receipt.id)
    receipt
  end

  # Links the receipts read lately that have no payment yet, for after a bank sync.
  def self.match_transactions!
    stored.where(purchased_at: 1.month.ago..).where.missing(:bank_transactions).find_each(&:match_transactions!)
  end

  # Reads the file and stores what it says. Reading again replaces the purchases.
  def read!
    reading = Receipts.read(upload.data, content_type: upload.content_type)

    transaction do
      merchant = Merchant.where(user:).find_or_create_by!(name: reading.merchant)
      twin = Receipt.stored.where(user:, merchant:, purchased_at: reading.purchased_at, total: reading.total).where.not(id:).first
      next update!(status: :duplicate, error: "The same receipt is already stored (##{twin.id})") if twin

      purchases.destroy_all
      reading.lines.each_with_index do |line, position|
        purchases.create!(product: Product.where(user:).find_or_create_by!(name: line.name), position:, **line.to_h)
      end
      update!(status: :stored, error: nil, merchant:, **reading.to_h.slice(:store, :number, :purchased_at, :total, :card))
    end

    match_transactions! if stored?
  rescue Receipts::Error => e
    update!(status: :failed, error: e.message.truncate(250))
  end

  # Links the booked payment: the user's transaction of the receipt's total, on the day of the
  # purchase or within MATCH_DAYS after it, that pays for no other receipt. When several fit,
  # the one naming the merchant; left unlinked when that isn't one either.
  def match_transactions!
    return unless stored? && bank_transactions.none?

    day = purchased_at.in_time_zone(Receipts::TIME_ZONE).to_date
    candidates = BankTransaction.booked.where(bank_account: user.bank_accounts, receipt_id: nil, amount: -total,
                                              occurred_on: day..(day + MATCH_DAYS)).to_a
    named = candidates.select { |candidate| candidate.counterparty_name.to_s.downcase.include?(merchant.name.split.first.downcase) }
    payment = candidates.one? ? candidates.first : (named.first if named.one?)
    payment&.update!(receipt: self)
  end
end
