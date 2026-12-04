# Someone who signs in. Each user has their own bank connections, categories, rules, loans, assets
# and categorizer runs and accounts; transactions and balances belong to a user through an account.
# Created with bin/rails users:create; there is no sign-up page.
class User < ApplicationRecord
  # The models with a user_id.
  OWNED_MODELS = %w[BankConnection BankAccount TransactionCategory CategorizationRule CategorizationRun Loan Subscription Asset Merchant Product Receipt Expense Income].freeze

  has_secure_password
  belongs_to :household, optional: true
  has_many :household_aliases, dependent: :destroy
  has_many :budgets, dependent: :destroy
  has_many :sessions, dependent: :destroy
  has_many :api_tokens, dependent: :destroy
  has_one :enable_banking_app, dependent: :destroy

  has_many :bank_connections
  has_many :bank_accounts
  has_many :bank_transactions, through: :bank_accounts
  has_many :transaction_categories
  has_many :categorization_rules
  has_many :categorization_runs
  has_many :loans
  has_many :subscriptions
  has_many :assets
  has_many :merchants
  has_many :products
  has_many :receipts
  has_many :expenses
  has_many :incomes

  # The bot this user's Telegram messages are sent with (Telegram::Chats), e.g. the one their own
  # Hermes polls; without one, the default bot from the credentials.
  encrypts :telegram_bot_token

  normalizes :email_address, with: ->(e) { e.strip.downcase }
  normalizes :telegram_bot_token, with: ->(token) { token.strip.presence }

  validates :email_address, presence: true, uniqueness: true
  validates :password, length: { minimum: 12 }, allow_nil: true
  validates :telegram_bot_token, format: { with: /\A\d+:[A-Za-z0-9_-]+\z/, message: "isn't a Telegram bot token" }, allow_nil: true

  # The first user: the default for rake tasks run without EMAIL=..., and the one who gets the
  # records from before there were users.
  def self.owner = order(:id).first

  # The users the nightly rules pass and categorizer run for: everyone who has categories, each
  # with a run of their own over their own transactions, categories, loans and rules.
  scope :categorizing, -> { where(id: TransactionCategory.select(:user_id)).order(:id) }

  # This user and the other members of their household, for the combined stats.
  def household_members
    household ? household.users.order(:id).to_a : [ self ]
  end

  # Gives this user every record that has no owner yet: the data from before there were users.
  # Fills in only, never moves a record from another user. Returns the count per model.
  def claim_unowned_records!
    transaction do
      OWNED_MODELS.to_h { |name| [ name, name.constantize.where(user_id: nil).update_all(user_id: id) ] }
    end
  end
end
