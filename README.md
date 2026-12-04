# Donna Moneypenny

A personal finance app. It fetches your bank transactions through
[Enable Banking](https://enablebanking.com), stores them in the database as events, and shows
you stats.

> I vibe coded this for personal use over one evening. I designed the architecture but did not
> review any of the actual code. I'm already happier with the result than any other similar
> app I've tried before.

## What it does

- **Fetches transactions.** Connect a bank through Enable Banking's open banking API. A daily
  job then pulls new transactions and account balances.
- **Stores them as events.** Every transaction lands in the database as it came from the bank,
  so stats can always be recomputed from the source.
- **Shows stats.** Income and expenses by category, net result, account balances and loan
  balances for any period, in euros or converted to another currency at the ECB rate.
- **Budgets.** A monthly total and per-category amounts from a start date, shown against the
  period's spending on the stats page.
- **Debts and cashflow.** What is left of the net after loan payments, what was paid on the
  debts and how much they shrank by their recorded balances (`loans:record_balance`), and for
  the loans marked as being paid off (`loans:paying_off`) the pace and the month they reach
  zero.
- **Prediction.** Where the net worth is heading over the next ten years, month by month: the
  average net of the last months minus the interest on the debts, which are paid by their
  monthly goals (`loans:monthly_goal`) and interest rates (`loans:interest_rate`,
  `accounts:interest_rate`), the highest rate first.
- **Investments.** What each one received and cost, and what is left after the payments on the
  loan taken for it (`loans:finance`).
- **Subscriptions.** Payments charged every month, found in the history
  (`subscriptions:detect`), with a Telegram message when one doesn't come.
- **Assets.** What is owned outside the bank accounts, like bitcoin or a car: how much is held
  from a day on and what one unit is worth, logged on the stats page or with `assets:create`
  and `assets:record`. An asset with a price source gets its price from the market (crypto
  from CoinGecko's public API, e.g. `SOURCE=coingecko COIN=bitcoin`), fetched every six hours
  and one a day back to the day it was first held, up to a year. Assets count in the net worth.
- **Receipts.** What was bought, product by product: a shop receipt sent in as a PDF or a
  picture (through the agent API, e.g. from Hermes on Telegram, or `receipts:add`) is read into
  its merchant, total and product lines, and linked to the card payment once that is booked.
  The K-Ruoka app's PDFs are parsed directly; every other receipt is read by Claude
  (`RECEIPT_MODEL`), and a receipt whose lines don't add up to its total is not stored.
- **Households.** Users in a household can see their stats combined, with payments between
  the members left out.

## Categorising transactions

There is no categoriser built in. Use your own LLM.

The app gives it everything it needs through a few rake tasks that print compact,
tab-separated text: the categories with their descriptions, how counterparties were categorised
before, and the oldest uncategorised transactions. The LLM decides, you preview, then write:

```sh
bin/rails transactions:categorization_context
bin/rails transactions:uncategorized LIMIT=200
bin/rails transactions:categorize ASSIGN="101=4,102=4,103=16" DRY_RUN=1
bin/rails transactions:categorize ASSIGN="101=4,102=4,103=16"
```

Writes only ever fill in what is missing, so anything you categorised by hand stays as it is.
Cash and other money outside the banks goes on a manual account
(`bin/rails accounts:create_manual NAME=Cash`), whose transactions you add with
`bin/rails transactions:create ACCOUNT=7 ON=2026-11-05 AMOUNT=-12.50 COUNTERPARTY="K-Market" CATEGORY=4`.
A ready-made [Claude Code skill](.claude/skills/categorize-transactions/SKILL.md) runs this
workflow end to end.

## Automatic categorisation

After every nightly sync, rules go first. A rule matches a reference, a reference prefix, or the
same amount to the same counterparty; rules are derived from your own history once a pattern
has held at least three times, and switch themselves off when you categorise a matching
transaction differently (`bin/rails rules:list`, `rules:upsert`, `rules:toggle`).

Then a background job sends the remaining uncategorised transactions to a model
(OpenAI GPT-6 Luna by default; `CATEGORIZER_MODEL` picks OpenAI `gpt-*`, Claude `claude-*` or TypeSafe `jev-*`) in batches, with the category
descriptions, the earlier decisions and every field of each transaction, and gets back a
decision per transaction in a fixed JSON schema. Both run once per user: each user's rules,
categories, loans and earlier decisions are their own, and nothing of one user's reaches
another's model context. Code guardrails then turn risky answers into
unsure ones. Every decision is stored with its reason. Confident ones are written only once
`CATEGORIZER_APPLY` is `true`; until then the job runs in shadow mode.

```sh
bin/rails credentials:edit                         # add openai: api_key: ... (or anthropic:, typesafe:)
bin/rails transactions:categorizer_eval SAMPLE=200 # precision on transactions you already categorised
bin/rails transactions:categorizer_run DRY_RUN=1   # one batch, printed, nothing stored
bin/rails transactions:categorizer_run ALL=1       # a run for every user now, as after the sync
bin/rails transactions:unsure                      # what the latest run wasn't sure about
bin/rails transactions:categorizer_runs            # every user's runs, tokens and cost
```

Every task acts for the first user unless `EMAIL=...` names another. Without an API key the job
does nothing.

## Telegram

A bot sends the reports after each sync, once the categorizer has run on the new
transactions: a weekly report on the first sync of the week (last week's income, expenses and
top categories, and this month against the budget), and one message when the month's spending
passes 50 and 100 % of the budget's monthly total, each once per month. After each user's
categorizer run, the user gets a list of the transactions still without a category, each listed
once, with ids to answer by (`transactions:categorize`). A user whose bank loans have had no
balance recorded in two weeks (`loans:record_balance`) is reminded, at most once a fortnight. A user and a household
each have a chat of their own; a household without one is reached through its members' chats.
Any bot's token works, also one another program already uses for its own chat: sending doesn't
interfere with receiving. A user can have a bot of their own (`telegram:bot`), such as the one their own
Hermes polls, so their messages arrive in the chat with their assistant; everyone else, and a
household's group chat, gets the default bot.

```sh
bin/rails credentials:edit                                 # add telegram: bot_token: ...
bin/rails telegram:link EMAIL=you@example.com CHAT_ID=123  # your chat with the bot
bin/rails telegram:link HOUSEHOLD=Home CHAT_ID=-456        # a group with the bot in it
bin/rails telegram:bot EMAIL=you@example.com              # send this user's messages with their own bot (asks for its token)
bin/rails telegram:test EMAIL=you@example.com
bin/rails telegram:weekly_report DRY_RUN=1                 # print instead of send
bin/rails telegram:budget_alerts DRY_RUN=1
bin/rails telegram:uncategorized DRY_RUN=1
bin/rails telegram:loan_balances DRY_RUN=1
```

`BUDGET_ALERT_THRESHOLDS` (default `50,100`) sets the percentages.

## Agent API

`/api` is a JSON API for agents such as Hermes. A request carries a bearer token that belongs to
one user and sees and changes only that user's data (`scope=household` on stats and budget
status combines the household, as on the stats page). Only a digest of the token is stored, so it is shown once.

```sh
bin/rails api_tokens:create NAME=hermes EMAIL=you@example.com  # or without EMAIL: one per user
bin/rails api_tokens:list
bin/rails api_tokens:revoke ID=3
curl -H "Authorization: Bearer donna_..." "https://your-host/api/stats?from=2026-10-01&to=2026-10-31"
```

| Endpoint | |
|---|---|
| `GET /api/stats?from=2026-10-01&to=2026-10-31` | Income and spending per category for the range (dates, both included), with the budget prorated to it |
| `GET /api/budget_status` | This month's budget, the alert thresholds passed and the ones already sent |
| `GET /api/uncategorized_transactions?limit=50` | Booked transactions without a category, with the categorizer's guess |
| `POST /api/categorizations` | `{"assignments": [{"transaction_id": 1, "category_id": 2}], "dry_run": false}`; fills in blanks only |
| `GET /api/categories`, `POST /api/categories` | `{"name", "kind", "parent", "description"}`; a taken name is refused |
| `GET /api/accounts`, `POST /api/accounts` | `{"name"}` creates a manual account (cash) |
| `POST /api/receipts` | A shop receipt as multipart `file` (PDF or picture); answers 202 while it is read |
| `GET /api/receipts`, `GET /api/receipts/:id` | Receipts with their status, merchant, total and payment; one with its product lines |
| `GET /api/transactions?from=2026-10-01&to=2026-10-31` | Every transaction in the range, oldest first, with its account, status and category |
| `POST /api/transactions` | `{"account_id", "date", "amount", "counterparty", "description", "category_id"}` on a manual account |

Reading the budget status or the uncategorized list doesn't count as sending them on Telegram. Errors come back as `{"error": "..."}`.

## Users

Every page needs a sign-in (Rails' built-in authentication). There is no sign-up page and no
password reset by email; users are created and their passwords changed from the command line:

```sh
bin/rails users:create EMAIL=you@example.com   # asks for the password (12+ characters)
bin/rails users:password EMAIL=you@example.com # also signs out its sessions
```

Each user has their own bank connections, categories, rules and loans. The first user created
also gets every record that has no owner yet. The nightly sync covers every connection, and the
rules pass and the categorizer run once per user who has categories, each on that user's data
alone. The rake tasks act for the first user unless `EMAIL=...` names another.

## Stack

Rails 8.1 on Ruby 3.4, MySQL, Solid Queue for the daily sync, deployed with Kamal.
