-- ============================================================================
-- UNIFIED PORTFOLIO, BANKING, BUDGETING, LOMBARD & CAPITAL HARVESTING SCHEMA
-- SQLite 3.35+ Compatible | 32 Entities | Dependency-Ordered
-- ----------------------------------------------------------------------------
-- FIXED VERSION — changes vs. the original file:
--   1. CHECK constraints added to every TEXT column whose comment listed a
--      fixed set of allowed values (status/type/enum-style fields), so the
--      database itself rejects bad values instead of relying on app code.
--      NOTE: instruments.instrument_type and loan_facilities.benchmark_rate_code
--      are the two most likely to need new values added later (new security
--      types, new benchmark rates) — tell me when that happens and I'll
--      extend the lists.
--   2. tax_lots: added CHECK constraints so remaining_quantity can't go
--      negative or exceed original_quantity.
--   3. bank_transactions.transfer_pair_id: now a real (deferrable) foreign
--      key back to bank_transactions, so a transfer leg can't point at a
--      row that doesn't exist. It's deferrable so both legs of a transfer
--      can still be inserted in one transaction regardless of order.
--   4. Added AFTER UPDATE triggers on the 3 tables that have both
--      created_at/updated_at (issuers, instruments, harvest_targets) so
--      updated_at actually refreshes on update — previously it was a
--      DEFAULT only, so it never changed after the initial insert.
--   5. Added indexes on the foreign-key/date columns that will be queried
--      most often (transactions, bank_transactions, cash_ledger, tax_lots,
--      projected_cashflows, corporate_actions, budget_lines).
--   6. projected_cashflows.source_id (previously a polymorphic TEXT column
--      with no real referential integrity) replaced with one nullable FK
--      column per source_type (transaction_id, schedule_id, corp_action_id,
--      harvest_event_id, facility_id, budget_line_id), each a genuine,
--      SQLite-enforced foreign key, plus a CHECK constraint guaranteeing
--      exactly the right one is populated for the row's source_type.
--      NOTE: source_type 'HARVEST_TARGET' was renamed to 'HARVEST_EVENT' and
--      now points at an actual triggered/executed harvest_events row rather
--      than the standing harvest_targets rule — i.e. a cashflow can only be
--      forecast once a harvest has fired, not from a rule that hasn't
--      triggered yet. 'MANUAL_ESTIMATE' is a new source_type with no backing
--      record at all. Flag if either of those isn't what you intended.
-- ============================================================================

PRAGMA foreign_keys = ON;

-- ============================================================================
-- DOMAIN 1: SECURITY MASTER & STRUCTURED PRODUCTS (10 ENTITIES)
-- ============================================================================

-- 1. Issuers
CREATE TABLE issuers (
    issuer_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    legal_name TEXT NOT NULL,
    lei TEXT UNIQUE,
    parent_issuer_id TEXT REFERENCES issuers(issuer_id),
    country_of_domicile TEXT,
    country_of_risk TEXT,
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    updated_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 2. Instruments (Core Hub)
CREATE TABLE instruments (
    instrument_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    issuer_id TEXT REFERENCES issuers(issuer_id),
    name TEXT NOT NULL,
    short_name TEXT,
    aa_identifier TEXT, -- AA broker-supplied raw identifier; used to match/enrich this row
    sq_identifier TEXT, -- SQ broker-supplied raw identifier; used to match/enrich this row
    aa_name TEXT,   -- AA broker-supplied raw name
    sq_name TEXT,   -- SQ broker-supplied raw name
    aa_symbol TEXT, -- AA broker-supplied raw symbol
    sq_symbol TEXT, -- SQ broker-supplied raw symbol
    figi TEXT, -- Bloomberg Financial Instrument Global Identifier, from OpenFIGI static-data enrichment
    asset_class TEXT NOT NULL CHECK (asset_class IN (
        'EQUITY', 'FIXED_INCOME', 'DERIVATIVE', 'FUND', 'STRUCTURED_PRODUCT', 'CASH', 'CRYPTO'
    )),
    instrument_type TEXT NOT NULL CHECK (instrument_type IN (
        'COMMON_STOCK', 'CORP_BOND', 'OPTION', 'ETF', 'AUTOCALLABLE_NOTE', 'CRYPTOCURRENCY'
    )), -- NOTE: extend this list as new instrument types are onboarded
    trading_currency TEXT NOT NULL,
    settlement_currency TEXT NOT NULL,
    primary_exchange_mic TEXT,
    settlement_cycle TEXT DEFAULT 'T+1',
    contract_multiplier REAL DEFAULT 1.0,
    price_quotation_factor REAL DEFAULT 1.0, -- e.g., 0.01 for bonds/notes quoted at 100 or pence
    tick_size REAL,
    is_active INTEGER DEFAULT 1 CHECK (is_active IN (0, 1)),
    issue_date TEXT,
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    updated_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 3. Instrument Identifiers
CREATE TABLE instrument_identifiers (
    identifier_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    id_type TEXT NOT NULL CHECK (id_type IN (
        'ISIN', 'CUSIP', 'SEDOL', 'FIGI', 'TICKER', 'RIC'
    )),
    id_value TEXT NOT NULL,
    exchange_mic TEXT,
    effective_from TEXT DEFAULT (date('now')),
    effective_to TEXT
);

CREATE UNIQUE INDEX uq_instrument_identifiers
    ON instrument_identifiers (id_type, id_value, COALESCE(exchange_mic, ''));

-- 4. Instrument Classifications
CREATE TABLE instrument_classifications (
    classification_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    taxonomy_scheme TEXT NOT NULL CHECK (taxonomy_scheme IN ('GICS', 'ICB', 'CUSTOM')),
    sector TEXT,
    industry_group TEXT,
    industry TEXT,
    sub_industry TEXT,
    UNIQUE (instrument_id, taxonomy_scheme)
);

-- 5. Fixed Income Details
CREATE TABLE fixed_income_details (
    instrument_id TEXT PRIMARY KEY REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    maturity_date TEXT NOT NULL,
    par_value REAL NOT NULL,
    coupon_rate REAL,
    coupon_type TEXT CHECK (coupon_type IS NULL OR coupon_type IN (
        'FIXED', 'FLOATING', 'ZERO', 'STEP_UP'
    )),
    coupon_frequency TEXT CHECK (coupon_frequency IS NULL OR coupon_frequency IN (
        'ANNUAL', 'SEMI_ANNUAL', 'QUARTERLY', 'MONTHLY'
    )),
    day_count_convention TEXT CHECK (day_count_convention IS NULL OR day_count_convention IN (
        '30/360', 'ACT/360', 'ACT/365', 'ACT/ACT'
    )),
    first_coupon_date TEXT,
    is_callable INTEGER DEFAULT 0 CHECK (is_callable IN (0, 1)),
    is_putable INTEGER DEFAULT 0 CHECK (is_putable IN (0, 1)),
    is_convertible INTEGER DEFAULT 0 CHECK (is_convertible IN (0, 1)),
    seniority TEXT
);

-- 6. Equity Details
CREATE TABLE equity_details (
    instrument_id TEXT PRIMARY KEY REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    share_class TEXT,
    voting_rights_per_share REAL DEFAULT 1.0,
    dividend_frequency TEXT,
    is_adr INTEGER DEFAULT 0 CHECK (is_adr IN (0, 1)),
    adr_ratio REAL,
    underlying_instrument_id TEXT REFERENCES instruments(instrument_id)
);

-- 7. Derivative Details
CREATE TABLE derivative_details (
    instrument_id TEXT PRIMARY KEY REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    underlying_instrument_id TEXT REFERENCES instruments(instrument_id),
    expiration_date TEXT NOT NULL,
    last_trading_date TEXT,
    option_type TEXT CHECK (option_type IS NULL OR option_type IN ('CALL', 'PUT')),
    exercise_style TEXT CHECK (exercise_style IS NULL OR exercise_style IN (
        'AMERICAN', 'EUROPEAN', 'BERMUDAN'
    )),
    strike_price REAL,
    settlement_type TEXT CHECK (settlement_type IS NULL OR settlement_type IN ('PHYSICAL', 'CASH'))
);

-- 8. Fund Details
CREATE TABLE fund_details (
    instrument_id TEXT PRIMARY KEY REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    fund_structure TEXT CHECK (fund_structure IS NULL OR fund_structure IN (
        'ETF', 'MUTUAL_FUND', 'UCITS', 'UNIT_TRUST'
    )),
    expense_ratio REAL,
    benchmark_instrument_id TEXT REFERENCES instruments(instrument_id),
    distribution_policy TEXT CHECK (distribution_policy IS NULL OR distribution_policy IN (
        'ACCUMULATING', 'DISTRIBUTING'
    )),
    domicile TEXT
);

-- 9. Structured Note Details (e.g., Goldman Sachs Notes)
CREATE TABLE structured_note_details (
    instrument_id TEXT PRIMARY KEY REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    payoff_structure TEXT NOT NULL CHECK (payoff_structure IN (
        'AUTOCALLABLE', 'BARRIER_REVERSE_CONVERTIBLE', 'TWIN_WIN', 'CAPITAL_PROTECTED'
    )),
    denomination REAL NOT NULL,
    strike_date TEXT NOT NULL,
    final_valuation_date TEXT NOT NULL,
    maturity_date TEXT NOT NULL,
    basket_type TEXT NOT NULL DEFAULT 'SINGLE' CHECK (basket_type IN (
        'SINGLE', 'WORST_OF', 'BEST_OF', 'EQUAL_WEIGHTED'
    )),
    capital_protection_pct REAL DEFAULT 0,
    participation_rate REAL DEFAULT 100.0,
    cap_level_pct REAL,
    autocall_trigger_pct REAL,
    autocall_step_down_pct REAL DEFAULT 0,
    coupon_barrier_pct REAL,
    knock_in_barrier_pct REAL,
    barrier_observation_type TEXT CHECK (barrier_observation_type IS NULL OR barrier_observation_type IN (
        'EUROPEAN_AT_MATURITY', 'AMERICAN_CONTINUOUS', 'DISCRETE_DATES'
    )),
    coupon_rate REAL,
    coupon_frequency TEXT,
    is_memory_coupon INTEGER DEFAULT 0 CHECK (is_memory_coupon IN (0, 1)),
    settlement_type TEXT DEFAULT 'CASH' CHECK (settlement_type IN ('CASH', 'PHYSICAL_DELIVERY'))
);

-- 10. Structured Note Underlyings
CREATE TABLE structured_note_underlyings (
    note_underlying_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    note_instrument_id TEXT NOT NULL REFERENCES structured_note_details(instrument_id) ON DELETE CASCADE,
    underlying_instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id),
    initial_strike_price REAL NOT NULL,
    weight REAL DEFAULT 1.0,
    UNIQUE (note_instrument_id, underlying_instrument_id)
);

-- ============================================================================
-- DOMAIN 2: CORPORATE ACTIONS & SCHEDULES (2 ENTITIES)
-- ============================================================================

-- 11. Instrument Schedules (Coupons, Autocall Observations, Call/Put Dates)
CREATE TABLE instrument_schedules (
    schedule_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id) ON DELETE CASCADE,
    event_type TEXT NOT NULL CHECK (event_type IN (
        'COUPON', 'AUTOCALL_OBSERVATION', 'CALL', 'PUT', 'SINKING_FUND'
    )),
    accrual_start_date TEXT,
    accrual_end_date TEXT,
    payment_date TEXT NOT NULL,
    rate_or_price REAL,
    UNIQUE (instrument_id, event_type, payment_date)
);

-- 12. Corporate Actions
CREATE TABLE corporate_actions (
    corp_action_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id),
    action_type TEXT NOT NULL CHECK (action_type IN (
        'CASH_DIVIDEND', 'STOCK_SPLIT', 'MERGER', 'SPIN_OFF', 'MATURITY', 'AUTOCALL_REDEMPTION'
    )),
    status TEXT DEFAULT 'ANNOUNCED' CHECK (status IN (
        'ANNOUNCED', 'CONFIRMED', 'PROCESSED', 'CANCELLED'
    )),
    declaration_date TEXT,
    ex_date TEXT NOT NULL,
    record_date TEXT,
    payment_date TEXT,
    cash_amount REAL,
    currency TEXT,
    ratio_from REAL,
    ratio_to REAL,
    target_instrument_id TEXT REFERENCES instruments(instrument_id),
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- ============================================================================
-- DOMAIN 3: MARKET DATA (2 ENTITIES)
-- ============================================================================

-- 13. Market Prices
CREATE TABLE market_prices (
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id),
    price_date TEXT NOT NULL,
    price_source TEXT NOT NULL,
    price_type TEXT NOT NULL CHECK (price_type IN (
        'CLOSE', 'BID', 'ASK', 'MID', 'DIRTY', 'CLEAN'
    )),
    price REAL NOT NULL,
    currency TEXT NOT NULL,
    accrued_interest REAL DEFAULT 0,
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    PRIMARY KEY (instrument_id, price_date, price_source, price_type)
);

-- 14. Foreign Exchange (FX) Rates (Single Source of Truth)
CREATE TABLE fx_rates (
    base_currency TEXT NOT NULL,
    quote_currency TEXT NOT NULL,
    rate_date TEXT NOT NULL,
    rate_source TEXT NOT NULL,
    spot_rate REAL NOT NULL,
    PRIMARY KEY (base_currency, quote_currency, rate_date, rate_source)
);

-- ============================================================================
-- DOMAIN 4: PORTFOLIOS, UNIFIED ACCOUNTS & POSITION ACCOUNTING (6 ENTITIES)
-- ============================================================================

-- 15. Portfolios
CREATE TABLE portfolios (
    portfolio_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    portfolio_code TEXT UNIQUE NOT NULL,
    portfolio_name TEXT NOT NULL,
    base_currency TEXT NOT NULL,
    inception_date TEXT NOT NULL,
    is_active INTEGER DEFAULT 1 CHECK (is_active IN (0, 1)),
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 16. Unified Accounts (Bank Accounts, Broker Sub-Accounts & Lombard Loan Accounts)
CREATE TABLE accounts (
    account_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    portfolio_id TEXT REFERENCES portfolios(portfolio_id), -- NULL for personal bank/credit cards
    institution_name TEXT NOT NULL,
    account_name TEXT NOT NULL,
    account_type TEXT NOT NULL CHECK (account_type IN (
        'CHECKING', 'SAVINGS', 'CREDIT_CARD', 'BROKERAGE_SUB_ACCOUNT', 'LOMBARD_LOAN'
    )),
    account_number_masked TEXT,
    currency TEXT NOT NULL,
    is_liquid INTEGER DEFAULT 1 CHECK (is_liquid IN (0, 1)),
    is_active INTEGER DEFAULT 1 CHECK (is_active IN (0, 1)),
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 17. Investment Transactions
CREATE TABLE transactions (
    transaction_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    portfolio_id TEXT NOT NULL REFERENCES portfolios(portfolio_id),
    sub_account_id TEXT REFERENCES accounts(account_id), -- Links trade to specific broker sub-account
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id),
    transaction_type TEXT NOT NULL CHECK (transaction_type IN (
        'BUY', 'SELL', 'DIVIDEND', 'COUPON', 'SPLIT', 'FEE'
    )),
    status TEXT DEFAULT 'SETTLED' CHECK (status IN ('PENDING', 'SETTLED', 'CANCELLED')),
    trade_date TEXT NOT NULL,
    settlement_date TEXT NOT NULL,
    quantity REAL NOT NULL,
    trade_price REAL NOT NULL,
    gross_amount REAL NOT NULL,
    accrued_interest REAL DEFAULT 0,
    commission_and_fees REAL DEFAULT 0,
    net_settlement_amount REAL NOT NULL,
    trade_currency TEXT NOT NULL,
    settlement_currency TEXT NOT NULL,
    fx_rate_to_base REAL DEFAULT 1.0,
    external_ref_id TEXT,
    corp_action_id TEXT REFERENCES corporate_actions(corp_action_id),
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 18. Tax Lots
CREATE TABLE tax_lots (
    lot_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    portfolio_id TEXT NOT NULL REFERENCES portfolios(portfolio_id),
    sub_account_id TEXT REFERENCES accounts(account_id),
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id),
    open_transaction_id TEXT NOT NULL REFERENCES transactions(transaction_id),
    acquisition_date TEXT NOT NULL,
    original_quantity REAL NOT NULL CHECK (original_quantity > 0),
    remaining_quantity REAL NOT NULL CHECK (remaining_quantity >= 0),
    cost_basis_local REAL NOT NULL,
    cost_basis_base REAL NOT NULL,
    is_closed INTEGER DEFAULT 0 CHECK (is_closed IN (0, 1)),
    CHECK (remaining_quantity <= original_quantity)
);

-- 19. Tax Lot Closures (Realized CGT & Lot Relief Audit Trail)
CREATE TABLE tax_lot_closures (
    closure_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    lot_id TEXT NOT NULL REFERENCES tax_lots(lot_id),
    close_transaction_id TEXT NOT NULL REFERENCES transactions(transaction_id),
    closed_quantity REAL NOT NULL CHECK (closed_quantity > 0),
    proceeds_local REAL NOT NULL,
    proceeds_base REAL NOT NULL,
    realized_pnl_base REAL NOT NULL,
    closure_date TEXT NOT NULL,
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 20. Daily Positions
CREATE TABLE daily_positions (
    portfolio_id TEXT NOT NULL REFERENCES portfolios(portfolio_id),
    sub_account_id TEXT NOT NULL REFERENCES accounts(account_id),
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id),
    position_date TEXT NOT NULL,
    quantity REAL NOT NULL,
    market_price REAL NOT NULL,
    market_value_local REAL NOT NULL,
    market_value_base REAL NOT NULL,
    cost_basis_base REAL NOT NULL,
    unrealized_pnl_base REAL NOT NULL,
    PRIMARY KEY (portfolio_id, sub_account_id, instrument_id, position_date)
);

-- ============================================================================
-- DOMAIN 5: BANKING, CATEGORIZATION & BUDGETING (6 ENTITIES)
-- ============================================================================

-- 21. Brokerage & Loan Cash Ledger
CREATE TABLE cash_ledger (
    cash_entry_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    account_id TEXT NOT NULL REFERENCES accounts(account_id),
    transaction_id TEXT REFERENCES transactions(transaction_id),
    entry_type TEXT NOT NULL CHECK (entry_type IN (
        'TRADE_SETTLEMENT', 'DIVIDEND_IN', 'COUPON_IN', 'DEPOSIT', 'WITHDRAWAL',
        'LOAN_DRAWDOWN', 'LOAN_REPAYMENT', 'FEE'
    )),
    status TEXT DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'SETTLED', 'CANCELLED')),
    trade_date TEXT NOT NULL,
    value_date TEXT NOT NULL,
    amount REAL NOT NULL,
    currency TEXT NOT NULL,
    fx_rate_to_base REAL DEFAULT 1.0,
    description TEXT,
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 22. Categories (Hierarchical Income, Expense & Transfer Taxonomy)
CREATE TABLE categories (
    category_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    parent_category_id TEXT REFERENCES categories(category_id),
    name TEXT NOT NULL,
    flow_type TEXT NOT NULL CHECK (flow_type IN (
        'INCOME', 'EXPENSE', 'TRANSFER', 'INVESTMENT_FLOW'
    )),
    is_essential INTEGER DEFAULT 1 CHECK (is_essential IN (0, 1)),
    icon_or_code TEXT,
    is_active INTEGER DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- 23. Bank Statements
CREATE TABLE bank_statements (
    statement_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    account_id TEXT NOT NULL REFERENCES accounts(account_id),
    statement_period_start TEXT NOT NULL,
    statement_period_end TEXT NOT NULL,
    opening_balance REAL NOT NULL,
    closing_balance REAL NOT NULL,
    currency TEXT NOT NULL,
    source_file_hash TEXT UNIQUE,
    is_reconciled INTEGER DEFAULT 0 CHECK (is_reconciled IN (0, 1)),
    imported_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 24. Bank Transactions (Everyday Income, Living Expenses & Transfers)
CREATE TABLE bank_transactions (
    bank_tx_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    account_id TEXT NOT NULL REFERENCES accounts(account_id),
    statement_id TEXT REFERENCES bank_statements(statement_id),
    category_id TEXT REFERENCES categories(category_id),
    linked_cash_entry_id TEXT REFERENCES cash_ledger(cash_entry_id),
    transfer_pair_id TEXT REFERENCES bank_transactions(bank_tx_id) DEFERRABLE INITIALLY DEFERRED,
    transaction_date TEXT NOT NULL,
    posting_date TEXT NOT NULL,
    status TEXT DEFAULT 'POSTED' CHECK (status IN ('PENDING', 'POSTED', 'RECONCILED')),
    amount REAL NOT NULL,
    currency TEXT NOT NULL,
    base_currency TEXT NOT NULL,
    fx_rate_date TEXT NOT NULL,
    fx_rate_source TEXT NOT NULL,
    fx_rate_to_base REAL NOT NULL,
    amount_base REAL NOT NULL,
    merchant_name TEXT,
    raw_description TEXT NOT NULL,
    external_tx_id TEXT,
    notes TEXT,
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    UNIQUE (account_id, external_tx_id)
);

-- 25. Budgets
CREATE TABLE budgets (
    budget_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    budget_name TEXT NOT NULL,
    base_currency TEXT NOT NULL,
    period_type TEXT NOT NULL CHECK (period_type IN ('MONTHLY', 'QUARTERLY', 'ANNUAL')),
    start_date TEXT NOT NULL,
    end_date TEXT NOT NULL,
    is_active INTEGER DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- 26. Budget Lines
CREATE TABLE budget_lines (
    budget_line_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    budget_id TEXT NOT NULL REFERENCES budgets(budget_id) ON DELETE CASCADE,
    category_id TEXT NOT NULL REFERENCES categories(category_id),
    period_start TEXT NOT NULL,
    period_end TEXT NOT NULL,
    planned_amount REAL NOT NULL,
    currency TEXT NOT NULL,
    fx_rate_date TEXT NOT NULL,
    fx_rate_source TEXT NOT NULL,
    fx_rate_to_base REAL NOT NULL DEFAULT 1.0,
    planned_amount_base REAL NOT NULL,
    rollover_unspent INTEGER DEFAULT 0 CHECK (rollover_unspent IN (0, 1)),
    UNIQUE (budget_id, category_id, period_start)
);

-- ============================================================================
-- DOMAIN 6: LOMBARD LOANS & SUB-ACCOUNT COLLATERAL (3 ENTITIES)
-- ============================================================================

-- 27. Loan Facilities
CREATE TABLE loan_facilities (
    facility_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    loan_account_id TEXT NOT NULL UNIQUE REFERENCES accounts(account_id),
    lender_issuer_id TEXT REFERENCES issuers(issuer_id),
    facility_reference TEXT,
    currency TEXT NOT NULL,
    credit_limit REAL NOT NULL,
    is_revolving INTEGER DEFAULT 1 CHECK (is_revolving IN (0, 1)),
    rate_type TEXT NOT NULL CHECK (rate_type IN ('FLOATING', 'FIXED')),
    benchmark_rate_code TEXT CHECK (benchmark_rate_code IS NULL OR benchmark_rate_code IN (
        'SOFR', 'EURIBOR_3M', 'JIBAR_3M', 'ZAR_PRIME'
    )), -- NOTE: extend this list as new lenders/benchmarks are added
    spread_bps REAL NOT NULL,
    day_count_convention TEXT DEFAULT 'ACT/360',
    interest_billing_frequency TEXT DEFAULT 'MONTHLY',
    margin_call_ltv_pct REAL NOT NULL,
    liquidation_ltv_pct REAL NOT NULL,
    start_date TEXT NOT NULL,
    review_or_maturity_date TEXT,
    is_active INTEGER DEFAULT 1 CHECK (is_active IN (0, 1)),
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 28. Loan Collateral Sub-Accounts (Sub-Account Level LTV Estimates)
CREATE TABLE loan_collateral_accounts (
    collateral_link_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    facility_id TEXT NOT NULL REFERENCES loan_facilities(facility_id) ON DELETE CASCADE,
    sub_account_id TEXT NOT NULL REFERENCES accounts(account_id),
    portfolio_id TEXT REFERENCES portfolios(portfolio_id),
    max_initial_ltv_pct REAL NOT NULL, -- Estimated advance rate per broker sub-account
    is_pledged INTEGER DEFAULT 1 CHECK (is_pledged IN (0, 1)),
    effective_from TEXT NOT NULL DEFAULT (date('now')),
    effective_to TEXT,
    UNIQUE (facility_id, sub_account_id, effective_from)
);

-- 29. Loan Balances (Daily Principal, Accrued Interest & LTV Snapshots)
CREATE TABLE loan_balances (
    facility_id TEXT NOT NULL REFERENCES loan_facilities(facility_id),
    balance_date TEXT NOT NULL,
    currency TEXT NOT NULL,
    principal_balance REAL NOT NULL,
    accrued_interest_unpaid REAL NOT NULL DEFAULT 0,
    effective_annual_rate REAL NOT NULL,
    daily_interest_accrual REAL NOT NULL,
    pledged_market_value REAL NOT NULL,
    estimated_lending_value REAL NOT NULL,
    broker_reported_lending_value REAL, -- Optional manual/statement override
    available_headroom REAL NOT NULL,
    current_ltv_pct REAL NOT NULL,
    fx_rate_to_base REAL NOT NULL,
    total_debt_base REAL NOT NULL,
    PRIMARY KEY (facility_id, balance_date)
);

-- ============================================================================
-- DOMAIN 7: CAPITAL HARVESTING & CASHFLOW FORECASTING (3 ENTITIES)
-- ============================================================================

-- 30. Harvest Targets (Constant-Value Profit-Skimming Rules)
CREATE TABLE harvest_targets (
    target_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    portfolio_id TEXT NOT NULL REFERENCES portfolios(portfolio_id),
    sub_account_id TEXT REFERENCES accounts(account_id),
    instrument_id TEXT NOT NULL REFERENCES instruments(instrument_id),
    currency TEXT NOT NULL,
    baseline_value REAL NOT NULL,
    target_growth_pct REAL NOT NULL,
    trigger_value REAL GENERATED ALWAYS AS (
        baseline_value * (1.0 + (target_growth_pct / 100.0))
    ) STORED,
    reset_mode TEXT NOT NULL DEFAULT 'RESET_TO_ORIGINAL' CHECK (reset_mode IN (
        'RESET_TO_ORIGINAL', 'RATCHET_PARTIAL'
    )),
    ratchet_retain_pct REAL DEFAULT 0.00,
    min_harvest_amount REAL DEFAULT 0,
    allow_fractional_shares INTEGER DEFAULT 0 CHECK (allow_fractional_shares IN (0, 1)),
    status TEXT DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'PAUSED', 'COMPLETED')),
    effective_from TEXT NOT NULL DEFAULT (date('now')),
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    updated_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE UNIQUE INDEX uq_active_harvest_target
    ON harvest_targets (
        portfolio_id,
        COALESCE(sub_account_id, '00000000-0000-0000-0000-000000000000'),
        instrument_id
    )
    WHERE status = 'ACTIVE';

-- 31. Harvest Events (Trigger Alerts & Executed Sales Audit Log)
CREATE TABLE harvest_events (
    harvest_event_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    target_id TEXT NOT NULL REFERENCES harvest_targets(target_id),
    triggered_date TEXT NOT NULL,
    status TEXT DEFAULT 'TRIGGERED' CHECK (status IN (
        'TRIGGERED', 'ORDER_PLACED', 'EXECUTED', 'SKIPPED'
    )),
    market_price_at_trigger REAL NOT NULL,
    position_qty_before REAL NOT NULL,
    market_value_before REAL NOT NULL,
    excess_value_to_harvest REAL NOT NULL,
    recommended_shares_to_sell REAL NOT NULL,
    transaction_id TEXT REFERENCES transactions(transaction_id),
    actual_shares_sold REAL,
    actual_net_proceeds REAL,
    new_baseline_value REAL NOT NULL,
    notes TEXT,
    created_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- 32. Projected Cashflows (Unified Liquidity, Dividend, Loan Interest & Budget Forecast)
-- NOTE: source_id was previously a single polymorphic TEXT column (not a real FK).
-- Replaced with one nullable FK column per source_type, each a genuine, enforced
-- foreign key, plus a CHECK that guarantees exactly the right one is populated.
-- HARVEST_TARGET was renamed to HARVEST_EVENT and now points at an actual
-- triggered/executed harvest_events row rather than the standing harvest_targets
-- rule — confirm that's the intent (it means a cashflow can only be forecast
-- once a harvest has actually fired, not from a rule that hasn't triggered yet).
-- MANUAL_ESTIMATE is new: a forecast line with no backing record at all.
CREATE TABLE projected_cashflows (
    projection_id TEXT PRIMARY KEY DEFAULT (
        lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' ||
        substr(lower(hex(randomblob(2))),2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))
    ),
    portfolio_id TEXT REFERENCES portfolios(portfolio_id),
    account_id TEXT REFERENCES accounts(account_id),
    instrument_id TEXT REFERENCES instruments(instrument_id),
    category_id TEXT REFERENCES categories(category_id),
    source_type TEXT NOT NULL CHECK (
        source_type IN (
            'UNSETTLED_TRADE', 'COUPON_SCHEDULE', 'DECLARED_DIVIDEND',
            'HARVEST_EVENT', 'LOAN_INTEREST', 'BUDGET_LINE', 'MANUAL_ESTIMATE'
        )
    ),
    transaction_id TEXT REFERENCES transactions(transaction_id) ON DELETE CASCADE,
    schedule_id TEXT REFERENCES instrument_schedules(schedule_id) ON DELETE CASCADE,
    corp_action_id TEXT REFERENCES corporate_actions(corp_action_id) ON DELETE CASCADE,
    harvest_event_id TEXT REFERENCES harvest_events(harvest_event_id) ON DELETE CASCADE,
    facility_id TEXT REFERENCES loan_facilities(facility_id) ON DELETE CASCADE,
    budget_line_id TEXT REFERENCES budget_lines(budget_line_id) ON DELETE CASCADE,
    expected_date TEXT NOT NULL,
    currency TEXT NOT NULL,
    projected_amount REAL NOT NULL,
    certainty_level TEXT NOT NULL CHECK (certainty_level IN (
        'CONTRACTUAL', 'DECLARED', 'BUDGETED', 'ESTIMATED'
    )),
    is_realized INTEGER DEFAULT 0 CHECK (is_realized IN (0, 1)),
    last_calculated_at TEXT DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    -- Enforces that exactly the right FK column is populated for each source_type
    CHECK (
        (source_type = 'UNSETTLED_TRADE'   AND transaction_id IS NOT NULL AND schedule_id IS NULL AND corp_action_id IS NULL AND harvest_event_id IS NULL AND facility_id IS NULL AND budget_line_id IS NULL) OR
        (source_type = 'COUPON_SCHEDULE'   AND schedule_id IS NOT NULL    AND transaction_id IS NULL AND corp_action_id IS NULL AND harvest_event_id IS NULL AND facility_id IS NULL AND budget_line_id IS NULL) OR
        (source_type = 'DECLARED_DIVIDEND' AND corp_action_id IS NOT NULL AND transaction_id IS NULL AND schedule_id IS NULL AND harvest_event_id IS NULL AND facility_id IS NULL AND budget_line_id IS NULL) OR
        (source_type = 'HARVEST_EVENT'     AND harvest_event_id IS NOT NULL AND transaction_id IS NULL AND schedule_id IS NULL AND corp_action_id IS NULL AND facility_id IS NULL AND budget_line_id IS NULL) OR
        (source_type = 'LOAN_INTEREST'     AND facility_id IS NOT NULL    AND transaction_id IS NULL AND schedule_id IS NULL AND corp_action_id IS NULL AND harvest_event_id IS NULL AND budget_line_id IS NULL) OR
        (source_type = 'BUDGET_LINE'       AND budget_line_id IS NOT NULL AND transaction_id IS NULL AND schedule_id IS NULL AND corp_action_id IS NULL AND harvest_event_id IS NULL AND facility_id IS NULL) OR
        (source_type = 'MANUAL_ESTIMATE'   AND transaction_id IS NULL     AND schedule_id IS NULL AND corp_action_id IS NULL AND harvest_event_id IS NULL AND facility_id IS NULL AND budget_line_id IS NULL)
    )
);

-- ============================================================================
-- DOMAIN 8: DATA INTEGRITY TRIGGERS & PERFORMANCE INDEXES
-- ============================================================================

-- updated_at refresh triggers (DEFAULT only fires on INSERT; these make the
-- column actually change on UPDATE, without recursing infinitely)
CREATE TRIGGER trg_issuers_updated_at
AFTER UPDATE ON issuers
FOR EACH ROW
WHEN NEW.updated_at = OLD.updated_at
BEGIN
    UPDATE issuers SET updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
    WHERE issuer_id = NEW.issuer_id;
END;

CREATE TRIGGER trg_instruments_updated_at
AFTER UPDATE ON instruments
FOR EACH ROW
WHEN NEW.updated_at = OLD.updated_at
BEGIN
    UPDATE instruments SET updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
    WHERE instrument_id = NEW.instrument_id;
END;

CREATE TRIGGER trg_harvest_targets_updated_at
AFTER UPDATE ON harvest_targets
FOR EACH ROW
WHEN NEW.updated_at = OLD.updated_at
BEGIN
    UPDATE harvest_targets SET updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
    WHERE target_id = NEW.target_id;
END;

-- Indexes on the lookups that will run most often
CREATE INDEX idx_transactions_portfolio_date ON transactions(portfolio_id, trade_date);
CREATE INDEX idx_transactions_instrument ON transactions(instrument_id);
CREATE INDEX idx_daily_positions_date ON daily_positions(position_date);
CREATE INDEX idx_bank_transactions_account_date ON bank_transactions(account_id, transaction_date);
CREATE INDEX idx_bank_transactions_category ON bank_transactions(category_id);
CREATE INDEX idx_cash_ledger_account_date ON cash_ledger(account_id, value_date);
CREATE INDEX idx_tax_lots_portfolio_instrument ON tax_lots(portfolio_id, instrument_id);
CREATE INDEX idx_corporate_actions_instrument_date ON corporate_actions(instrument_id, ex_date);
CREATE INDEX idx_budget_lines_budget_period ON budget_lines(budget_id, period_start);
CREATE INDEX idx_projected_cashflows_date ON projected_cashflows(expected_date);
CREATE INDEX idx_projected_cashflows_portfolio ON projected_cashflows(portfolio_id);
CREATE INDEX idx_projected_cashflows_transaction ON projected_cashflows(transaction_id);
CREATE INDEX idx_projected_cashflows_schedule ON projected_cashflows(schedule_id);
CREATE INDEX idx_projected_cashflows_corp_action ON projected_cashflows(corp_action_id);
CREATE INDEX idx_projected_cashflows_harvest_event ON projected_cashflows(harvest_event_id);
CREATE INDEX idx_projected_cashflows_facility ON projected_cashflows(facility_id);
CREATE INDEX idx_projected_cashflows_budget_line ON projected_cashflows(budget_line_id);
