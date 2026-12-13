import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show IconData;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'package:moneyfy/db/transaction_event_name.dart';
import 'package:moneyfy/features/analysis/services/investment_review/daily_investment_review_models.dart';
import 'package:moneyfy/features/portfolio/models/asset_group_icon.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/utils/number_formatters.dart';
import 'package:moneyfy/utils/risk_adjusted_performance_calculator.dart';

part 'app_database_records.dart';
part 'app_database_asset_lifecycle.dart';
part 'app_database_holding_reversals.dart';
part 'app_database_tables.dart';
part 'app_database_calculations.dart';
part 'app_database.g.dart';

const Uuid _uuid = Uuid();
const _ledgerHistoryDate =
    "REPLACE(REPLACE(SUBSTR(TRIM(te.occurred_at), 1, 10), '.', '-'), '/', '-')";
const _ledgerHistoryOrder =
    '''
  $_ledgerHistoryDate DESC,
  COALESCE(
    JULIANDAY($_ledgerHistoryDate || NULLIF(SUBSTR(TRIM(te.occurred_at), 11), ''), 'utc'),
    JULIANDAY(REPLACE(te.last_modified_at, '+00:00', ''), 'utc')
  ) DESC,
  te.id DESC,
  tl.id DESC
''';

@DriftDatabase(
  tables: [
    Assets,
    Holdings,
    Transactions,
    CashAccounts,
    CashTransactions,
    TransactionEvents,
    TransactionLines,
    MarketNewsCaches,
    CompanyNewsCaches,
    DailyPortfolioSnapshots,
    DailyPortfolioSnapshotItems,
    DailyPortfolioSnapshotHoldingItems,
    AssetAllocationTargets,
    ExchangeRates,
    PortfolioDailyReturns,
    BenchmarkPrices,
    DailyInvestmentReviews,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase._internal() : super(_openConnection());

  AppDatabase.forTesting(super.executor);

  static final AppDatabase _personal = AppDatabase._internal();
  static AppDatabase? _demo;

  static AppDatabase get instance => _demo ?? _personal;
  static bool get isDemo => _demo != null;

  // A demo never opens the personal database or persists a user session.
  AppDatabase.demo() : super(NativeDatabase.memory());

  static AppDatabase? switchDemo(AppDatabase? next) {
    if (next != null && identical(next, _personal)) {
      throw ArgumentError('Cannot use the personal database for a demo');
    }
    final previous = _demo;
    _demo = next;
    return previous;
  }

  @override
  int get schemaVersion => 43;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await migrator.createAll();
      await _ensureCashTables();
      await _ensureLedgerTables();
      await _ensureHoldingMoveReturnIndexes();
      await _ensureNewsCacheTables();
      await _ensureStockQuoteCache();
      await _ensurePortfolioDiagnosisCacheTable();
      await _ensurePortfolioDailyReturnsTable();
      await _ensureBenchmarkPricesTable();
      await _ensureDailyInvestmentReviewsTable();
      await _createCurrentTablesIfNeeded();
      await _migrateLegacyCashHoldingsToCashAccounts();
      await _backfillAllClientIds();
    },
    onUpgrade: (migrator, from, to) async {
      if (from < 42 && await _tableExists('assets')) {
        if (!await _columnExists('assets', 'closed_at')) {
          await migrator.addColumn(assets, assets.closedAt);
        }
        if (!await _columnExists('assets', 'pending_closed')) {
          await migrator.addColumn(assets, assets.pendingClosed);
        }
      }
      await _createCurrentTablesIfNeeded();
      if (from < 41 &&
          await _tableExists('holdings') &&
          !await _columnExists('holdings', 'instrument_asset_type')) {
        await migrator.addColumn(holdings, holdings.instrumentAssetType);
      }
      await _ensureCashTables();
      await _ensureLedgerTables();
      if (from < 40 &&
          !await _columnExists('transaction_events', 'related_move_client_id')) {
        await migrator.addColumn(transactionEvents, transactionEvents.relatedMoveClientId);
      }
      if (from < 40) await _ensureHoldingMoveReturnIndexes();
      await _ensureNewsCacheTables();
      await _ensureStockQuoteCache();
      await _ensurePortfolioDiagnosisCacheTable();
      await _ensurePortfolioDailyReturnsTable();
      await _ensureBenchmarkPricesTable();
      await _ensureDailyInvestmentReviewsTable();

      if (from < 10 && await _tableExists('assets')) {
        await customStatement(
          "ALTER TABLE assets ADD COLUMN currency_code TEXT NOT NULL DEFAULT 'KRW'",
        );
      }

      if (from < 11 && await _tableExists('holdings')) {
        await customStatement(
          "ALTER TABLE holdings ADD COLUMN currency_code TEXT NOT NULL DEFAULT 'KRW'",
        );
      }

      if (from < 12 && await _tableExists('holdings')) {
        await customStatement(
          'ALTER TABLE holdings ADD COLUMN market_updated_at TEXT',
        );
      }

      if (from < 13 && await _tableExists('holdings')) {
        await customStatement(
          "ALTER TABLE holdings ADD COLUMN exchange_code TEXT NOT NULL DEFAULT ''",
        );
      }

      if (from < 14 && await _tableExists('assets')) {
        await customStatement(
          "ALTER TABLE assets ADD COLUMN alias TEXT NOT NULL DEFAULT ''",
        );
        await customStatement(
          "UPDATE assets SET alias = title WHERE alias = ''",
        );
      }

      if (from < 15 && await _tableExists('assets')) {
        await customStatement(
          "ALTER TABLE assets ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0",
        );
      }

      if (from < 15 && await _tableExists('holdings')) {
        await customStatement(
          "ALTER TABLE holdings ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0",
        );
      }

      if (from < 16) {
        await customStatement('''
              CREATE TABLE IF NOT EXISTS snapshot_notes (
                snapshot_date TEXT NOT NULL PRIMARY KEY,
                note TEXT NOT NULL DEFAULT ''
              )
            ''');
      }

      if (from < 17) {
        await customStatement('''
              CREATE TABLE IF NOT EXISTS daily_portfolio_snapshot_holding_items (
                id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                snapshot_id INTEGER NOT NULL REFERENCES daily_portfolio_snapshots(id),
                asset_id INTEGER,
                asset_title TEXT NOT NULL,
                holding_id INTEGER,
                holding_name TEXT NOT NULL,
                holding_symbol TEXT NOT NULL,
                currency_code TEXT NOT NULL,
                quantity REAL NOT NULL,
                total_purchase_amount REAL NOT NULL,
                total_valuation_amount REAL NOT NULL,
                profit_amount REAL NOT NULL,
                profit_rate REAL NOT NULL
              )
            ''');
      }

      if (from < 18 && await _tableExists('assets')) {
        await customStatement(
          "ALTER TABLE assets ADD COLUMN asset_type TEXT NOT NULL DEFAULT '주식'",
        );
        await customStatement(
          "UPDATE assets SET asset_type = title WHERE asset_type = '주식'",
        );
      }

      if (from < 19) {
        await _migrateLegacyCashHoldingsToCashAccounts();
      }

      if (from < 20 && await _tableExists('cash_accounts')) {
        if (!await _columnExists('cash_accounts', 'base_balance')) {
          await customStatement(
            "ALTER TABLE cash_accounts ADD COLUMN base_balance REAL NOT NULL DEFAULT 0",
          );
        }
        await _backfillCashAccountBaseBalances();
      }

      if (from < 21 && await _tableExists('cash_transactions')) {
        if (!await _columnExists(
          'cash_transactions',
          'linked_transaction_id',
        )) {
          await customStatement(
            'ALTER TABLE cash_transactions ADD COLUMN linked_transaction_id INTEGER',
          );
        }
      }

      if (from < 22) {
        await customStatement('''
              CREATE TABLE IF NOT EXISTS daily_portfolio_snapshot_cash_accounts (
                id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                snapshot_id INTEGER NOT NULL REFERENCES daily_portfolio_snapshots(id),
                asset_id INTEGER,
                asset_title TEXT NOT NULL,
                cash_account_id INTEGER,
                cash_account_name TEXT NOT NULL,
                currency_code TEXT NOT NULL,
                balance REAL NOT NULL,
                note TEXT NOT NULL DEFAULT ''
              )
            ''');
        await _backfillExistingSnapshotCashAccounts();
      }

      if (from < 23) {
        if (await _tableExists('assets') &&
            !await _columnExists('assets', 'client_id')) {
          await customStatement('ALTER TABLE assets ADD COLUMN client_id TEXT');
        }
        if (await _tableExists('holdings') &&
            !await _columnExists('holdings', 'client_id')) {
          await customStatement(
            'ALTER TABLE holdings ADD COLUMN client_id TEXT',
          );
        }
        if (await _tableExists('transactions') &&
            !await _columnExists('transactions', 'client_id')) {
          await customStatement(
            'ALTER TABLE transactions ADD COLUMN client_id TEXT',
          );
        }
        if (await _tableExists('cash_accounts') &&
            !await _columnExists('cash_accounts', 'client_id')) {
          await customStatement(
            'ALTER TABLE cash_accounts ADD COLUMN client_id TEXT',
          );
        }
        if (await _tableExists('cash_transactions') &&
            !await _columnExists('cash_transactions', 'client_id')) {
          await customStatement(
            'ALTER TABLE cash_transactions ADD COLUMN client_id TEXT',
          );
        }
        await _backfillAllClientIds();
      }

      if (from < 24 && await _tableExists('daily_portfolio_snapshots')) {
        if (!await _columnExists(
          'daily_portfolio_snapshots',
          'exchange_rate',
        )) {
          await customStatement(
            'ALTER TABLE daily_portfolio_snapshots ADD COLUMN exchange_rate REAL NOT NULL DEFAULT 1',
          );
        }
      }

      if (from < 26) {
        await _ensureLocalSyncMetadataColumns();
      }
      if (from < 27) {
        await _ensureNewsCacheTables();
      }
      if (from < 28) {
        await _ensureNormalizedTransactionColumns();
        await _backfillNormalizedTransactionColumns();
      }
      if (from < 29) {
        await _ensureLedgerTables();
      }
      if (from < 30) {
        await rebuildNormalizedLedgerFromLegacy(markDirty: false);
      }
      if (from < 31) {
        await _ensureLedgerLineLegacySourceColumns();
        await rebuildNormalizedLedgerFromLegacy(markDirty: false);
      }
      if (from < 32) {
        await _ensureTransactionEventFlowCategoryColumn();
        await _backfillTransactionEventFlowCategories();
      }
      if (from < 33) {
        await _ensureLedgerLineRealizedPnlSourceColumn();
      }
      if (from < 34) {
        await _ensureHoldingCurrencyBasisColumns();
        await _ensureLedgerLineCurrencyBasisColumns();
      }
      if (from < 35) {
        await _ensurePortfolioDailyReturnsTable();
      }
      if (from < 36) {
        await _ensureBenchmarkPricesTable();
      }
      if (from < 37) {
        await _ensureDailyInvestmentReviewsTable();
      }
      if (from < 39 &&
          await _tableExists('holdings') &&
          await _tableExists('assets')) {
        await transaction(_normalizeLedgerTransactionNames);
      }

      await _ensureSeedExchangeRateIfEmpty();
    },
  );

  String _syncTimestamp() => DateTime.now().toIso8601String();

  Future<void> _normalizeLedgerTransactionNames([int? eventId]) async {
    final rows = await customSelect(
      '''
        $transactionEventNameContextSql
        WHERE e.deleted_at IS NULL ${eventId == null ? '' : 'AND e.id = ?'}
        GROUP BY e.id, e.client_id, e.kind, e.title, e.memo, e.last_modified_at
      ''',
      variables: [if (eventId != null) Variable.withInt(eventId)],
    ).get();
    for (final row in rows) {
      final name = normalizeTransactionEventName(row.data);
      if (name.title == row.read<String>('title') &&
          name.memo == row.read<String>('memo')) {
        continue;
      }
      await (update(
        transactionEvents,
      )..where((table) => table.id.equals(row.read<int>('id')))).write(
        TransactionEventsCompanion(
          title: Value(name.title),
          memo: Value(name.memo),
        ),
      );
    }
  }

  double _initialAveragePriceSource({
    required String currencyCode,
    required double averagePrice,
  }) {
    return currencyCode == 'USD' ? 0 : averagePrice;
  }

  double _initialAveragePurchaseFxRate({
    required String currencyCode,
    required double averagePriceSource,
    required double averagePriceKrw,
  }) {
    if (currencyCode != 'USD') return 1;
    if (averagePriceSource <= 0) return 0;
    return averagePriceKrw / averagePriceSource;
  }

  Value<double> _costBasisSourceDeltaValue({
    required String currencyCode,
    required double costBasisDelta,
  }) {
    return Value(currencyCode == 'USD' ? 0 : costBasisDelta);
  }

  double _holdingAveragePriceKrw(Holding holding) {
    return holding.averagePriceKrw > 0
        ? holding.averagePriceKrw
        : holding.averagePrice;
  }

  double _holdingCostBasisKrw(Holding holding) {
    return holding.costBasisKrw > 0
        ? holding.costBasisKrw
        : holding.quantity * _holdingAveragePriceKrw(holding);
  }

  double _holdingSourceCostBasis(Holding holding) {
    if (holding.currencyCode != 'USD') {
      return _holdingCostBasisKrw(holding);
    }
    return holding.averagePriceSource > 0
        ? holding.quantity * holding.averagePriceSource
        : 0;
  }

  String _transactionFlowCategoryForCashType(String type) {
    return switch (_normalizeTransactionType(type)) {
      '입금' => TransactionFlowCategory.externalDeposit,
      '출금' => TransactionFlowCategory.externalWithdrawal,
      _ => TransactionFlowCategory.internal,
    };
  }

  Future<void> _softDeleteByIds(String tableName, List<int> ids) async {
    if (ids.isEmpty) return;
    final deletedAt = _syncTimestamp();
    final placeholders = List.filled(ids.length, '?').join(', ');
    await customStatement(
      'UPDATE $tableName SET dirty = 1, last_modified_at = ?, deleted_at = ? WHERE id IN ($placeholders)',
      [deletedAt, deletedAt, ...ids],
    );
  }

  Future<void> _ensureLocalSyncMetadataColumns() async {
    final tableNames = [
      'assets',
      'holdings',
      'transactions',
      'cash_accounts',
      'cash_transactions',
      'transaction_events',
      'transaction_lines',
    ];

    for (final tableName in tableNames) {
      if (!await _tableExists(tableName)) continue;
      if (!await _columnExists(tableName, 'dirty')) {
        await customStatement(
          'ALTER TABLE $tableName ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _columnExists(tableName, 'last_modified_at')) {
        await customStatement(
          'ALTER TABLE $tableName ADD COLUMN last_modified_at TEXT',
        );
      }
      if (!await _columnExists(tableName, 'deleted_at')) {
        await customStatement(
          'ALTER TABLE $tableName ADD COLUMN deleted_at TEXT',
        );
      }
    }
  }

  Future<void> _ensureNormalizedTransactionColumns() async {
    if (await _tableExists('transactions')) {
      final transactionColumns = <String, String>{
        'unit_price': 'REAL NOT NULL DEFAULT 0',
        'quantity_value': 'REAL NOT NULL DEFAULT 0',
        'gross_amount': 'REAL NOT NULL DEFAULT 0',
        'cash_flow_amount': 'REAL NOT NULL DEFAULT 0',
        'realized_profit_amount': 'REAL NOT NULL DEFAULT 0',
      };
      for (final entry in transactionColumns.entries) {
        if (!await _columnExists('transactions', entry.key)) {
          await customStatement(
            'ALTER TABLE transactions ADD COLUMN ${entry.key} ${entry.value}',
          );
        }
      }
    }

    if (await _tableExists('cash_transactions')) {
      final cashTransactionColumns = <String, String>{
        'amount_value': 'REAL NOT NULL DEFAULT 0',
        'cash_flow_amount': 'REAL NOT NULL DEFAULT 0',
      };
      for (final entry in cashTransactionColumns.entries) {
        if (!await _columnExists('cash_transactions', entry.key)) {
          await customStatement(
            'ALTER TABLE cash_transactions ADD COLUMN ${entry.key} ${entry.value}',
          );
        }
      }
    }
  }

  Future<void> _ensureLedgerTables() async {
    await _ensureHoldingCurrencyBasisColumns();

    await customStatement('''
      CREATE TABLE IF NOT EXISTS transaction_events (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        client_id TEXT,
        dirty INTEGER NOT NULL DEFAULT 0,
        last_modified_at TEXT,
        deleted_at TEXT,
        occurred_at TEXT NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        memo TEXT NOT NULL DEFAULT '',
        source TEXT NOT NULL DEFAULT 'manual',
        flow_category TEXT NOT NULL DEFAULT 'internal',
        legacy_source_table TEXT,
        legacy_source_id INTEGER,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await customStatement('''
      CREATE TABLE IF NOT EXISTS transaction_lines (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        event_id INTEGER NOT NULL REFERENCES transaction_events(id),
        asset_id INTEGER REFERENCES assets(id),
        holding_id INTEGER REFERENCES holdings(id),
        cash_account_id INTEGER REFERENCES cash_accounts(id),
        client_id TEXT,
        dirty INTEGER NOT NULL DEFAULT 0,
        last_modified_at TEXT,
        deleted_at TEXT,
        legacy_source_table TEXT,
        legacy_source_id INTEGER,
        action TEXT NOT NULL,
        currency_code TEXT NOT NULL DEFAULT 'KRW',
        quantity_delta REAL NOT NULL DEFAULT 0,
        cash_delta REAL NOT NULL DEFAULT 0,
        unit_price REAL NOT NULL DEFAULT 0,
        gross_amount REAL NOT NULL DEFAULT 0,
        fee_amount REAL NOT NULL DEFAULT 0,
        tax_amount REAL NOT NULL DEFAULT 0,
        cost_basis_delta REAL NOT NULL DEFAULT 0,
        cost_basis_source_delta REAL NOT NULL DEFAULT 0,
        realized_pnl REAL NOT NULL DEFAULT 0,
        realized_pnl_source TEXT NOT NULL DEFAULT 'auto',
        fx_rate REAL,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await customStatement(
      'CREATE INDEX IF NOT EXISTS transaction_events_deleted_at_idx ON transaction_events(deleted_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS transaction_events_kind_idx ON transaction_events(kind)',
    );
    await _ensureTransactionEventFlowCategoryColumn();
    await customStatement(
      'CREATE INDEX IF NOT EXISTS transaction_lines_event_id_idx ON transaction_lines(event_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS transaction_lines_holding_id_idx ON transaction_lines(holding_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS transaction_lines_cash_account_id_idx ON transaction_lines(cash_account_id)',
    );
    await _ensureLedgerLineLegacySourceColumns();
    await _ensureLedgerLineRealizedPnlSourceColumn();
    await _ensureLedgerLineCurrencyBasisColumns();
  }

  Future<void> _ensureHoldingCurrencyBasisColumns() async {
    if (!await _tableExists('holdings')) return;
    final columns = <String, String>{
      'average_price_source': 'REAL NOT NULL DEFAULT 0',
      'average_price_krw': 'REAL NOT NULL DEFAULT 0',
      'average_purchase_fx_rate': 'REAL NOT NULL DEFAULT 1',
      'cost_basis_krw': 'REAL NOT NULL DEFAULT 0',
    };
    for (final entry in columns.entries) {
      if (!await _columnExists('holdings', entry.key)) {
        await customStatement(
          'ALTER TABLE holdings ADD COLUMN ${entry.key} ${entry.value}',
        );
      }
    }
    await customStatement('''
      UPDATE holdings
      SET
        average_price_source = CASE
          WHEN currency_code = 'USD' THEN average_price_source
          WHEN average_price_source = 0 THEN average_price
          ELSE average_price_source
        END,
        average_price_krw = CASE
          WHEN average_price_krw = 0 THEN average_price
          ELSE average_price_krw
        END,
        average_purchase_fx_rate = CASE
          WHEN currency_code = 'USD' AND average_price_source > 0
            AND average_purchase_fx_rate = 0
            THEN average_price_krw / average_price_source
          WHEN currency_code = 'USD' AND average_price_source > 0
            THEN average_purchase_fx_rate
          WHEN currency_code = 'USD' THEN 0
          ELSE 1
        END,
        cost_basis_krw = CASE
          WHEN cost_basis_krw = 0 THEN quantity * average_price
          ELSE cost_basis_krw
        END
    ''');
  }

  Future<void> _ensureLedgerLineCurrencyBasisColumns() async {
    if (!await _tableExists('transaction_lines')) return;
    if (!await _columnExists('transaction_lines', 'cost_basis_source_delta')) {
      await customStatement(
        'ALTER TABLE transaction_lines ADD COLUMN cost_basis_source_delta REAL NOT NULL DEFAULT 0',
      );
    }
    await customStatement('''
      UPDATE transaction_lines
      SET cost_basis_source_delta = cost_basis_delta
      WHERE cost_basis_source_delta = 0
        AND COALESCE(currency_code, 'KRW') <> 'USD'
    ''');
  }

  Future<void> _ensureLedgerLineRealizedPnlSourceColumn() async {
    if (!await _tableExists('transaction_lines')) return;
    if (!await _columnExists('transaction_lines', 'realized_pnl_source')) {
      await customStatement(
        "ALTER TABLE transaction_lines ADD COLUMN realized_pnl_source TEXT NOT NULL DEFAULT 'auto'",
      );
    }
  }

  Future<void> _ensureTransactionEventFlowCategoryColumn() async {
    if (!await _tableExists('transaction_events')) return;
    if (!await _columnExists('transaction_events', 'flow_category')) {
      await customStatement(
        "ALTER TABLE transaction_events ADD COLUMN flow_category TEXT NOT NULL DEFAULT 'internal'",
      );
    }
    await customStatement(
      'CREATE INDEX IF NOT EXISTS transaction_events_flow_category_idx ON transaction_events(flow_category)',
    );
  }

  Future<void> _ensurePortfolioDailyReturnsTable() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS portfolio_daily_returns (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        local_user_id TEXT NOT NULL,
        return_date TEXT NOT NULL,
        beginning_value_krw REAL,
        ending_value_krw REAL NOT NULL,
        portfolio_value_krw REAL NOT NULL,
        external_cash_flow_krw REAL NOT NULL DEFAULT 0,
        daily_return REAL,
        data_quality TEXT NOT NULL DEFAULT 'complete',
        calculation_version INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE(local_user_id, return_date)
      )
    ''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS portfolio_daily_returns_user_date_idx ON portfolio_daily_returns(local_user_id, return_date)',
    );
  }

  Future<void> _ensureBenchmarkPricesTable() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS benchmark_prices (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        benchmark_code TEXT NOT NULL,
        price_date TEXT NOT NULL,
        close_price REAL NOT NULL,
        adjusted_close_price REAL,
        currency_code TEXT NOT NULL DEFAULT 'KRW',
        fx_rate_to_krw REAL,
        source TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE(benchmark_code, price_date)
      )
    ''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS benchmark_prices_code_date_idx ON benchmark_prices(benchmark_code, price_date)',
    );
  }

  Future<void> _ensureDailyInvestmentReviewsTable() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS daily_investment_reviews (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        review_date TEXT NOT NULL UNIQUE,
        status TEXT NOT NULL,
        mode TEXT NOT NULL,
        performance_note TEXT NOT NULL DEFAULT '',
        trade_review_note TEXT NOT NULL DEFAULT '',
        selected_decision_tags TEXT NOT NULL DEFAULT '[]',
        selected_no_trade_reasons TEXT NOT NULL DEFAULT '[]',
        selected_emotions TEXT NOT NULL DEFAULT '[]',
        principle_check TEXT NOT NULL DEFAULT 'notApplicable',
        risk_note TEXT NOT NULL DEFAULT '',
        insight_good TEXT NOT NULL DEFAULT '',
        insight_weak TEXT NOT NULL DEFAULT '',
        insight_repeat_or_avoid TEXT NOT NULL DEFAULT '',
        next_plan TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        completed_at TEXT
      )
    ''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS daily_investment_reviews_date_idx '
      'ON daily_investment_reviews(review_date)',
    );
  }

  Future<void> _backfillTransactionEventFlowCategories() async {
    if (!await _tableExists('transaction_events') ||
        !await _tableExists('transaction_lines')) {
      return;
    }
    await customStatement('''
      UPDATE transaction_events
      SET flow_category = 'internal'
      WHERE flow_category IS NULL OR flow_category = ''
    ''');
    await customStatement('''
      UPDATE transaction_events
      SET flow_category = 'external_deposit'
      WHERE kind = 'cash_flow'
        AND deleted_at IS NULL
        AND EXISTS (
          SELECT 1
          FROM transaction_lines
          WHERE transaction_lines.event_id = transaction_events.id
            AND transaction_lines.deleted_at IS NULL
            AND transaction_lines.action = 'deposit'
        )
    ''');
    await customStatement('''
      UPDATE transaction_events
      SET flow_category = 'external_withdrawal'
      WHERE kind = 'cash_flow'
        AND deleted_at IS NULL
        AND EXISTS (
          SELECT 1
          FROM transaction_lines
          WHERE transaction_lines.event_id = transaction_events.id
            AND transaction_lines.deleted_at IS NULL
            AND transaction_lines.action = 'withdrawal'
        )
    ''');
  }

  Future<void> _ensureLedgerLineLegacySourceColumns() async {
    if (!await _tableExists('transaction_lines')) return;
    if (!await _columnExists('transaction_lines', 'legacy_source_table')) {
      await customStatement(
        'ALTER TABLE transaction_lines ADD COLUMN legacy_source_table TEXT',
      );
    }
    if (!await _columnExists('transaction_lines', 'legacy_source_id')) {
      await customStatement(
        'ALTER TABLE transaction_lines ADD COLUMN legacy_source_id INTEGER',
      );
    }
  }

  Future<void> _backfillNormalizedTransactionColumns() async {
    if (await _tableExists('holdings')) {
      final holdingIds = await customSelect(
        'SELECT id FROM holdings',
        readsFrom: {holdings},
      ).get();
      for (final row in holdingIds) {
        await _recalculateHoldingFromTransactions(
          row.read<int>('id'),
          markDirty: false,
        );
      }
    }

    if (await _tableExists('cash_accounts')) {
      final cashAccountIds = await customSelect(
        'SELECT id FROM cash_accounts',
        readsFrom: {cashAccounts},
      ).get();
      for (final row in cashAccountIds) {
        await _recalculateCashAccountFromTransactions(
          row.read<int>('id'),
          markDirty: false,
        );
      }
    }
  }

  Future<void> rebuildNormalizedLedgerFromLegacy({
    bool markDirty = false,
  }) async {
    await _ensureLedgerTables();

    await transaction(() async {
      await delete(transactionLines).go();
      await delete(transactionEvents).go();

      final holdingRows = await select(holdings).get();
      final holdingById = {for (final row in holdingRows) row.id: row};
      final cashAccountRows = await select(cashAccounts).get();
      final cashAccountById = {for (final row in cashAccountRows) row.id: row};

      await _insertLegacyInvestmentLedger(
        holdingById: holdingById,
        cashAccountById: cashAccountById,
        markDirty: markDirty,
      );
      await _insertLegacyCashLedger(
        cashAccountById: cashAccountById,
        markDirty: markDirty,
      );
      await _normalizeLedgerTransactionNames();
    });
  }

  Future<void> _refreshSnapshotAndLedgerAfterLegacyMutation({
    Set<int> investmentHoldingIds = const {},
    bool cashLedgerChanged = false,
  }) async {
    if (investmentHoldingIds.isEmpty && !cashLedgerChanged) {
      await rebuildNormalizedLedgerFromLegacy(markDirty: true);
    } else {
      await _refreshNormalizedLedgerFromLegacyScope(
        investmentHoldingIds: investmentHoldingIds,
        cashLedgerChanged: cashLedgerChanged,
        markDirty: true,
        softDeleteOldLedger: true,
      );
    }
    await refreshTodaySnapshot();
  }

  Future<void> _refreshNormalizedLedgerFromLegacyScope({
    Set<int> investmentHoldingIds = const {},
    bool cashLedgerChanged = false,
    bool markDirty = false,
    bool softDeleteOldLedger = false,
  }) async {
    await _ensureLedgerTables();

    await transaction(() async {
      final holdingRows = await select(holdings).get();
      final holdingById = {for (final row in holdingRows) row.id: row};
      final cashAccountRows = await select(cashAccounts).get();
      final cashAccountById = {for (final row in cashAccountRows) row.id: row};

      if (investmentHoldingIds.isNotEmpty) {
        final transactionIds = await _legacyTransactionIdsForHoldingIds(
          investmentHoldingIds,
        );
        await _deleteLedgerEventsForLegacySources(
          sourceTable: 'transactions',
          sourceIds: transactionIds,
          softDelete: softDeleteOldLedger,
          markDirty: markDirty,
        );
        await _insertLegacyInvestmentLedger(
          holdingById: holdingById,
          cashAccountById: cashAccountById,
          markDirty: markDirty,
          holdingIds: investmentHoldingIds,
        );
      }

      if (cashLedgerChanged) {
        await _deleteLedgerEventsForLegacyTable(
          'cash_transactions',
          softDelete: softDeleteOldLedger,
          markDirty: markDirty,
        );
        await _insertLegacyCashLedger(
          cashAccountById: cashAccountById,
          markDirty: markDirty,
        );
      }
      await _normalizeLedgerTransactionNames();
    });

    for (final holdingId in investmentHoldingIds) {
      await _recalculateHoldingFromLedgerLines(holdingId, markDirty: markDirty);
    }
    if (investmentHoldingIds.isNotEmpty) {
      final placeholders = List.filled(
        investmentHoldingIds.length,
        '?',
      ).join(', ');
      final rows = await customSelect(
        '''
          SELECT DISTINCT settlement.cash_account_id AS cash_account_id
          FROM transaction_lines investment
          INNER JOIN transaction_events te ON te.id = investment.event_id
          INNER JOIN transaction_lines settlement
            ON settlement.event_id = investment.event_id
          WHERE investment.deleted_at IS NULL
            AND settlement.deleted_at IS NULL
            AND te.deleted_at IS NULL
            AND investment.holding_id IN ($placeholders)
            AND settlement.cash_account_id IS NOT NULL
        ''',
        variables: investmentHoldingIds
            .map((holdingId) => Variable.withInt(holdingId))
            .toList(),
        readsFrom: {transactionEvents, transactionLines},
      ).get();
      for (final row in rows) {
        await _recalculateCashAccountFromLedgerLines(
          row.read<int>('cash_account_id'),
          markDirty: markDirty,
        );
      }
    }
    if (cashLedgerChanged) {
      final cashAccountRows = await select(cashAccounts).get();
      for (final account in cashAccountRows) {
        await _recalculateCashAccountFromLedgerLines(
          account.id,
          markDirty: markDirty,
        );
      }
    }
  }

  Future<List<int>> _legacyTransactionIdsForHoldingIds(
    Set<int> holdingIds,
  ) async {
    if (holdingIds.isEmpty) return const [];
    final rows = await (select(
      transactions,
    )..where((table) => table.holdingId.isIn(holdingIds.toList()))).get();
    return rows.map((row) => row.id).toList(growable: false);
  }

  Future<void> _deleteLedgerEventsForLegacyTable(
    String sourceTable, {
    bool softDelete = false,
    bool markDirty = false,
  }) async {
    final rows = await (select(
      transactionEvents,
    )..where((table) => table.legacySourceTable.equals(sourceTable))).get();
    await _deleteLedgerEvents(
      rows.map((row) => row.id).toList(growable: false),
      softDelete: softDelete,
      markDirty: markDirty,
    );
  }

  Future<void> _deleteLedgerEventsForLegacySources({
    required String sourceTable,
    required List<int> sourceIds,
    bool softDelete = false,
    bool markDirty = false,
  }) async {
    if (sourceIds.isEmpty) return;
    final rows =
        await (select(transactionEvents)..where(
              (table) =>
                  table.legacySourceTable.equals(sourceTable) &
                  table.legacySourceId.isIn(sourceIds),
            ))
            .get();
    await _deleteLedgerEvents(
      rows.map((row) => row.id).toList(growable: false),
      softDelete: softDelete,
      markDirty: markDirty,
    );
  }

  Future<void> _deleteLedgerEvents(
    List<int> eventIds, {
    bool softDelete = false,
    bool markDirty = false,
  }) async {
    if (eventIds.isEmpty) return;
    if (softDelete) {
      final timestamp = _syncTimestamp();
      await (update(
        transactionLines,
      )..where((table) => table.eventId.isIn(eventIds))).write(
        TransactionLinesCompanion(
          deletedAt: Value(timestamp),
          dirty: Value(markDirty),
          lastModifiedAt: Value(markDirty ? timestamp : null),
        ),
      );
      await (update(
        transactionEvents,
      )..where((table) => table.id.isIn(eventIds))).write(
        TransactionEventsCompanion(
          deletedAt: Value(timestamp),
          dirty: Value(markDirty),
          lastModifiedAt: Value(markDirty ? timestamp : null),
        ),
      );
      return;
    }
    await (delete(
      transactionLines,
    )..where((table) => table.eventId.isIn(eventIds))).go();
    await (delete(
      transactionEvents,
    )..where((table) => table.id.isIn(eventIds))).go();
  }

  Future<Map<int, LedgerHoldingPerformanceRecord>>
  fetchLedgerHoldingPerformanceByHoldingId({
    DateTime? from,
    DateTime? to,
  }) async {
    final dateWhere = _ledgerDateWhereClause(from: from, to: to);
    final visibleLineWhere = _visibleLedgerLineWhereClause(
      includeCashAccounts: false,
      includeUnlinkedLines: false,
    );
    final rows = await customSelect(
      '''
        SELECT
          tl.holding_id AS holding_id,
          COALESCE(SUM(quantity_delta), 0) AS quantity,
          COALESCE(SUM(cost_basis_delta), 0) AS remaining_cost,
          COALESCE(SUM(realized_pnl), 0) AS realized_pnl,
          COALESCE(SUM(
            CASE
              WHEN action IN ('dividend', 'interest') THEN
                CASE
                  WHEN ABS(COALESCE(gross_amount, 0)) > 0 THEN ABS(gross_amount)
                  ELSE ABS(COALESCE(cash_delta, 0))
                END
              ELSE 0
            END
          ), 0) AS income_amount,
          COALESCE(SUM(CASE WHEN action = 'buy' THEN gross_amount ELSE 0 END), 0) AS buy_amount,
          COALESCE(SUM(CASE WHEN action = 'sell' THEN gross_amount ELSE 0 END), 0) AS sell_amount
        FROM transaction_lines tl
        INNER JOIN transaction_events te
          ON te.id = tl.event_id
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('snapshot_restore', 'history_display')
        LEFT JOIN holdings h
          ON h.id = tl.holding_id
        LEFT JOIN assets a
          ON a.id = COALESCE(tl.asset_id, h.asset_id)
        WHERE tl.deleted_at IS NULL
          AND tl.holding_id IS NOT NULL
          $dateWhere
          $visibleLineWhere
        GROUP BY tl.holding_id
      ''',
      variables: _ledgerDateVariables(from: from, to: to),
      readsFrom: {transactionEvents, transactionLines, holdings, assets},
    ).get();

    return {
      for (final row in rows)
        row.read<int>('holding_id'): LedgerHoldingPerformanceRecord(
          holdingId: row.read<int>('holding_id'),
          quantity: row.read<double>('quantity'),
          remainingCost: row.read<double>('remaining_cost'),
          realizedPnl: row.read<double>('realized_pnl'),
          incomeAmount: row.read<double>('income_amount'),
          buyAmount: row.read<double>('buy_amount'),
          sellAmount: row.read<double>('sell_amount'),
        ),
    };
  }

  Future<LedgerPortfolioPerformanceRecord> fetchLedgerPortfolioPerformance({
    DateTime? from,
    DateTime? to,
  }) async {
    final dateWhere = _ledgerDateWhereClause(from: from, to: to);
    final visibleLineWhere = _visibleLedgerLineWhereClause();
    final row = await customSelect(
      '''
        SELECT
          COALESCE(SUM(realized_pnl), 0) AS realized_pnl,
          COALESCE(SUM(
            CASE
              WHEN action IN ('dividend', 'interest') THEN
                CASE
                  WHEN ABS(COALESCE(gross_amount, 0)) > 0 THEN ABS(gross_amount)
                  ELSE ABS(COALESCE(cash_delta, 0))
                END
              ELSE 0
            END
          ), 0) AS income_amount,
          COALESCE(SUM(
            CASE
              WHEN action = 'fee' THEN
                CASE
                  WHEN ABS(COALESCE(cash_delta, 0)) > 0 THEN ABS(cash_delta)
                  ELSE ABS(COALESCE(gross_amount, 0))
                END
              ELSE 0
            END
          ), 0) AS fee_amount,
          COALESCE(SUM(
            CASE
              WHEN action = 'tax' THEN
                CASE
                  WHEN ABS(COALESCE(cash_delta, 0)) > 0 THEN ABS(cash_delta)
                  ELSE ABS(COALESCE(gross_amount, 0))
                END
              ELSE 0
            END
          ), 0) AS tax_amount,
          COALESCE(SUM(CASE WHEN action IN ('deposit', 'withdrawal', 'opening_cash') THEN cash_delta ELSE 0 END), 0) AS external_cash_flow_amount,
          COALESCE(SUM(CASE WHEN action IN ('deposit', 'opening_cash') THEN ABS(cash_delta) ELSE 0 END), 0) AS external_deposit_amount,
          COALESCE(SUM(CASE WHEN action = 'withdrawal' THEN ABS(cash_delta) ELSE 0 END), 0) AS external_withdrawal_amount,
          COALESCE(SUM(CASE WHEN action = 'settlement' AND te.kind != 'income' THEN cash_delta ELSE 0 END), 0) AS trade_settlement_cash_flow_amount,
          COALESCE(SUM(CASE WHEN action IN ('transfer_out', 'transfer_in', 'fx_out', 'fx_in') THEN ABS(cash_delta) ELSE 0 END), 0) AS internal_cash_movement_amount,
          COALESCE(SUM(CASE WHEN action = 'buy' THEN gross_amount ELSE 0 END), 0) AS buy_amount,
          COALESCE(SUM(CASE WHEN action = 'sell' THEN gross_amount ELSE 0 END), 0) AS sell_amount,
          COALESCE(SUM(CASE WHEN action = 'buy' THEN 1 ELSE 0 END), 0) AS buy_count,
          COALESCE(SUM(CASE WHEN action = 'sell' THEN 1 ELSE 0 END), 0) AS sell_count,
          COALESCE(SUM(CASE WHEN action IN ('dividend', 'interest') THEN 1 ELSE 0 END), 0) AS income_count,
          COALESCE(SUM(CASE WHEN action IN ('deposit', 'withdrawal', 'opening_cash', 'transfer_out', 'transfer_in', 'fx_out', 'fx_in') THEN 1 ELSE 0 END), 0) AS cash_flow_count
        FROM transaction_lines tl
        INNER JOIN transaction_events te
          ON te.id = tl.event_id
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('snapshot_restore', 'history_display')
        LEFT JOIN holdings h
          ON h.id = tl.holding_id
        LEFT JOIN cash_accounts ca
          ON ca.id = tl.cash_account_id
        LEFT JOIN assets a
          ON a.id = COALESCE(tl.asset_id, h.asset_id, ca.asset_id)
        WHERE tl.deleted_at IS NULL
          $dateWhere
          $visibleLineWhere
      ''',
      variables: _ledgerDateVariables(from: from, to: to),
      readsFrom: {
        transactionEvents,
        transactionLines,
        holdings,
        cashAccounts,
        assets,
      },
    ).getSingle();

    return LedgerPortfolioPerformanceRecord(
      realizedPnl: row.read<double>('realized_pnl'),
      incomeAmount: row.read<double>('income_amount'),
      feeAmount: row.read<double>('fee_amount'),
      taxAmount: row.read<double>('tax_amount'),
      externalCashFlowAmount: row.read<double>('external_cash_flow_amount'),
      externalDepositAmount: row.read<double>('external_deposit_amount'),
      externalWithdrawalAmount: row.read<double>('external_withdrawal_amount'),
      tradeSettlementCashFlowAmount: row.read<double>(
        'trade_settlement_cash_flow_amount',
      ),
      internalCashMovementAmount: row.read<double>(
        'internal_cash_movement_amount',
      ),
      buyAmount: row.read<double>('buy_amount'),
      sellAmount: row.read<double>('sell_amount'),
      buyCount: row.read<int>('buy_count'),
      sellCount: row.read<int>('sell_count'),
      incomeCount: row.read<int>('income_count'),
      cashFlowCount: row.read<int>('cash_flow_count'),
    );
  }

  Future<Map<String, LedgerPortfolioPerformanceRecord>>
  fetchLedgerPortfolioPerformanceByCurrency({
    DateTime? from,
    DateTime? to,
  }) async {
    final dateWhere = _ledgerDateWhereClause(from: from, to: to);
    final visibleLineWhere = _visibleLedgerLineWhereClause();
    final rows = await customSelect(
      '''
        SELECT
          COALESCE(NULLIF(tl.currency_code, ''), 'KRW') AS currency_code,
          COALESCE(SUM(realized_pnl), 0) AS realized_pnl,
          COALESCE(SUM(
            CASE
              WHEN action IN ('dividend', 'interest') THEN
                CASE
                  WHEN ABS(COALESCE(gross_amount, 0)) > 0 THEN ABS(gross_amount)
                  ELSE ABS(COALESCE(cash_delta, 0))
                END
              ELSE 0
            END
          ), 0) AS income_amount,
          COALESCE(SUM(
            CASE
              WHEN action = 'fee' THEN
                CASE
                  WHEN ABS(COALESCE(cash_delta, 0)) > 0 THEN ABS(cash_delta)
                  ELSE ABS(COALESCE(gross_amount, 0))
                END
              ELSE 0
            END
          ), 0) AS fee_amount,
          COALESCE(SUM(
            CASE
              WHEN action = 'tax' THEN
                CASE
                  WHEN ABS(COALESCE(cash_delta, 0)) > 0 THEN ABS(cash_delta)
                  ELSE ABS(COALESCE(gross_amount, 0))
                END
              ELSE 0
            END
          ), 0) AS tax_amount,
          COALESCE(SUM(CASE WHEN action IN ('deposit', 'withdrawal', 'opening_cash') THEN cash_delta ELSE 0 END), 0) AS external_cash_flow_amount,
          COALESCE(SUM(CASE WHEN action IN ('deposit', 'opening_cash') THEN ABS(cash_delta) ELSE 0 END), 0) AS external_deposit_amount,
          COALESCE(SUM(CASE WHEN action = 'withdrawal' THEN ABS(cash_delta) ELSE 0 END), 0) AS external_withdrawal_amount,
          COALESCE(SUM(CASE WHEN action = 'settlement' AND te.kind != 'income' THEN cash_delta ELSE 0 END), 0) AS trade_settlement_cash_flow_amount,
          COALESCE(SUM(CASE WHEN action IN ('transfer_out', 'transfer_in', 'fx_out', 'fx_in') THEN ABS(cash_delta) ELSE 0 END), 0) AS internal_cash_movement_amount,
          COALESCE(SUM(CASE WHEN action = 'buy' THEN gross_amount ELSE 0 END), 0) AS buy_amount,
          COALESCE(SUM(CASE WHEN action = 'sell' THEN gross_amount ELSE 0 END), 0) AS sell_amount,
          COALESCE(SUM(CASE WHEN action = 'buy' THEN 1 ELSE 0 END), 0) AS buy_count,
          COALESCE(SUM(CASE WHEN action = 'sell' THEN 1 ELSE 0 END), 0) AS sell_count,
          COALESCE(SUM(CASE WHEN action IN ('dividend', 'interest') THEN 1 ELSE 0 END), 0) AS income_count,
          COALESCE(SUM(CASE WHEN action IN ('deposit', 'withdrawal', 'opening_cash', 'transfer_out', 'transfer_in', 'fx_out', 'fx_in') THEN 1 ELSE 0 END), 0) AS cash_flow_count
        FROM transaction_lines tl
        INNER JOIN transaction_events te
          ON te.id = tl.event_id
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('snapshot_restore', 'history_display')
        LEFT JOIN holdings h
          ON h.id = tl.holding_id
        LEFT JOIN cash_accounts ca
          ON ca.id = tl.cash_account_id
        LEFT JOIN assets a
          ON a.id = COALESCE(tl.asset_id, h.asset_id, ca.asset_id)
        WHERE tl.deleted_at IS NULL
          $dateWhere
          $visibleLineWhere
        GROUP BY COALESCE(NULLIF(tl.currency_code, ''), 'KRW')
      ''',
      variables: _ledgerDateVariables(from: from, to: to),
      readsFrom: {
        transactionEvents,
        transactionLines,
        holdings,
        cashAccounts,
        assets,
      },
    ).get();

    return {
      for (final row in rows)
        row.read<String>('currency_code'): LedgerPortfolioPerformanceRecord(
          currencyCode: row.read<String>('currency_code'),
          realizedPnl: row.read<double>('realized_pnl'),
          incomeAmount: row.read<double>('income_amount'),
          feeAmount: row.read<double>('fee_amount'),
          taxAmount: row.read<double>('tax_amount'),
          externalCashFlowAmount: row.read<double>('external_cash_flow_amount'),
          externalDepositAmount: row.read<double>('external_deposit_amount'),
          externalWithdrawalAmount: row.read<double>(
            'external_withdrawal_amount',
          ),
          tradeSettlementCashFlowAmount: row.read<double>(
            'trade_settlement_cash_flow_amount',
          ),
          internalCashMovementAmount: row.read<double>(
            'internal_cash_movement_amount',
          ),
          buyAmount: row.read<double>('buy_amount'),
          sellAmount: row.read<double>('sell_amount'),
          buyCount: row.read<int>('buy_count'),
          sellCount: row.read<int>('sell_count'),
          incomeCount: row.read<int>('income_count'),
          cashFlowCount: row.read<int>('cash_flow_count'),
        ),
    };
  }

  Future<List<LedgerMonthlyPerformanceRecord>>
  fetchLedgerMonthlyPerformanceByCurrency({
    DateTime? from,
    DateTime? to,
  }) async {
    final dateWhere = _ledgerDateWhereClause(from: from, to: to);
    final visibleLineWhere = _visibleLedgerLineWhereClause();
    final rows = await customSelect(
      '''
        SELECT
          SUBSTR(REPLACE(te.occurred_at, '.', '-'), 1, 7) AS month,
          COALESCE(NULLIF(tl.currency_code, ''), 'KRW') AS currency_code,
          COALESCE(SUM(tl.realized_pnl), 0) AS realized_pnl,
          COALESCE(SUM(
            CASE
              WHEN tl.action IN ('dividend', 'interest') THEN
                CASE
                  WHEN ABS(COALESCE(tl.gross_amount, 0)) > 0 THEN ABS(tl.gross_amount)
                  ELSE ABS(COALESCE(tl.cash_delta, 0))
                END
              ELSE 0
            END
          ), 0) AS income_amount,
          COALESCE(SUM(
            CASE
              WHEN tl.action = 'fee' THEN
                CASE
                  WHEN ABS(COALESCE(tl.cash_delta, 0)) > 0 THEN ABS(tl.cash_delta)
                  ELSE ABS(COALESCE(tl.gross_amount, 0))
                END
              ELSE 0
            END
          ), 0) AS fee_amount,
          COALESCE(SUM(
            CASE
              WHEN tl.action = 'tax' THEN
                CASE
                  WHEN ABS(COALESCE(tl.cash_delta, 0)) > 0 THEN ABS(tl.cash_delta)
                  ELSE ABS(COALESCE(tl.gross_amount, 0))
                END
              ELSE 0
            END
          ), 0) AS tax_amount,
          COALESCE(SUM(CASE WHEN tl.action = 'buy' THEN tl.gross_amount ELSE 0 END), 0) AS buy_amount,
          COALESCE(SUM(CASE WHEN tl.action = 'sell' THEN tl.gross_amount ELSE 0 END), 0) AS sell_amount
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        LEFT JOIN holdings h
          ON h.id = tl.holding_id
        LEFT JOIN cash_accounts ca
          ON ca.id = tl.cash_account_id
        LEFT JOIN assets a
          ON a.id = COALESCE(tl.asset_id, h.asset_id, ca.asset_id)
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('snapshot_restore', 'history_display')
          $dateWhere
          $visibleLineWhere
          AND tl.action IN (
            'sell',
            'dividend',
            'interest',
            'fee',
            'tax'
          )
        GROUP BY
          SUBSTR(REPLACE(te.occurred_at, '.', '-'), 1, 7),
          COALESCE(NULLIF(tl.currency_code, ''), 'KRW')
        ORDER BY month DESC, currency_code ASC
      ''',
      variables: _ledgerDateVariables(from: from, to: to),
      readsFrom: {
        transactionEvents,
        transactionLines,
        holdings,
        cashAccounts,
        assets,
      },
    ).get();

    return rows
        .map(
          (row) => LedgerMonthlyPerformanceRecord(
            month: row.read<String>('month'),
            currencyCode: row.read<String>('currency_code'),
            realizedPnl: row.read<double>('realized_pnl'),
            incomeAmount: row.read<double>('income_amount'),
            feeAmount: row.read<double>('fee_amount'),
            taxAmount: row.read<double>('tax_amount'),
            buyAmount: row.read<double>('buy_amount'),
            sellAmount: row.read<double>('sell_amount'),
          ),
        )
        .toList(growable: false);
  }

  Future<List<LedgerStateParityIssue>> fetchLedgerStateParityIssues({
    double tolerance = 0.000001,
  }) async {
    final holdingRows = await customSelect(
      '''
        SELECT
          h.id AS id,
          h.quantity AS expected_value,
          COALESCE(
            SUM(CASE WHEN te.id IS NULL THEN 0 ELSE tl.quantity_delta END),
            0
          ) AS ledger_value
        FROM holdings h
        LEFT JOIN transaction_lines tl
          ON tl.holding_id = h.id
          AND tl.deleted_at IS NULL
        LEFT JOIN transaction_events te
          ON te.id = tl.event_id
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('history_display', 'record_only')
        WHERE h.deleted_at IS NULL
        GROUP BY h.id
        HAVING ABS(
          h.quantity - COALESCE(
            SUM(CASE WHEN te.id IS NULL THEN 0 ELSE tl.quantity_delta END),
            0
          )
        ) > ?
      ''',
      variables: [Variable.withReal(tolerance)],
      readsFrom: {holdings, transactionEvents, transactionLines},
    ).get();

    final cashRows = await customSelect(
      '''
        SELECT
          ca.id AS id,
          ca.balance AS expected_value,
          ca.base_balance + COALESCE(
            SUM(CASE WHEN te.id IS NULL THEN 0 ELSE tl.cash_delta END),
            0
          ) AS ledger_value
        FROM cash_accounts ca
        LEFT JOIN transaction_lines tl
          ON tl.cash_account_id = ca.id
          AND tl.deleted_at IS NULL
        LEFT JOIN transaction_events te
          ON te.id = tl.event_id
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('history_display', 'record_only')
        WHERE ca.deleted_at IS NULL
        GROUP BY ca.id
        HAVING ABS(
          ca.balance - (
            ca.base_balance + COALESCE(
              SUM(CASE WHEN te.id IS NULL THEN 0 ELSE tl.cash_delta END),
              0
            )
          )
        ) > ?
      ''',
      variables: [Variable.withReal(tolerance)],
      readsFrom: {cashAccounts, transactionEvents, transactionLines},
    ).get();

    return [
      for (final row in holdingRows)
        LedgerStateParityIssue(
          kind: 'holding_quantity',
          id: row.read<int>('id'),
          expectedValue: row.read<double>('expected_value'),
          ledgerValue: row.read<double>('ledger_value'),
        ),
      for (final row in cashRows)
        LedgerStateParityIssue(
          kind: 'cash_balance',
          id: row.read<int>('id'),
          expectedValue: row.read<double>('expected_value'),
          ledgerValue: row.read<double>('ledger_value'),
        ),
    ];
  }

  Future<List<LedgerIncomeTransactionRecord>>
  fetchLedgerIncomeTransactions() async {
    final rows = await customSelect(
      '''
        SELECT
          te.occurred_at AS date,
          tl.action AS action,
          CASE
            WHEN COALESCE(a.alias, '') != '' THEN a.alias
            ELSE COALESCE(a.title, '')
          END AS asset_name,
          COALESCE(h.name, ca.name, '') AS holding_name,
          COALESCE(h.symbol, '') AS symbol,
          COALESCE(NULLIF(tl.currency_code, ''), h.currency_code, ca.currency_code, 'KRW') AS currency_code,
          CASE
            WHEN ABS(COALESCE(tl.gross_amount, 0)) > 0 THEN ABS(tl.gross_amount)
            ELSE ABS(COALESCE(tl.cash_delta, 0))
          END AS amount
        FROM transaction_lines tl
        INNER JOIN transaction_events te
          ON te.id = tl.event_id
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('snapshot_restore', 'history_display')
        LEFT JOIN holdings h
          ON h.id = tl.holding_id
        LEFT JOIN cash_accounts ca
          ON ca.id = tl.cash_account_id
        LEFT JOIN assets a
          ON a.id = COALESCE(tl.asset_id, h.asset_id, ca.asset_id)
        WHERE tl.deleted_at IS NULL
          AND tl.action IN ('dividend', 'interest')
        ORDER BY $_ledgerHistoryOrder
      ''',
      readsFrom: {
        transactionEvents,
        transactionLines,
        holdings,
        cashAccounts,
        assets,
      },
    ).get();

    return rows
        .map(
          (row) => LedgerIncomeTransactionRecord(
            date: row.read<String>('date'),
            action: row.read<String>('action'),
            assetName: row.read<String>('asset_name'),
            holdingName: row.read<String>('holding_name'),
            symbol: row.read<String>('symbol'),
            currencyCode: row.read<String>('currency_code'),
            amount: row.read<double>('amount'),
          ),
        )
        .toList(growable: false);
  }

  Future<List<LedgerPerformanceEventRecord>> fetchLedgerPerformanceEvents({
    DateTime? from,
    DateTime? to,
    String? action,
    int? holdingId,
  }) async {
    final dateWhere = _ledgerDateWhereClause(from: from, to: to);
    final actionWhere = action == null ? '' : ' AND tl.action = ?';
    final holdingWhere = holdingId == null ? '' : ' AND tl.holding_id = ?';
    final rows = await customSelect(
      '''
        SELECT
          te.id AS event_id,
          tl.id AS line_id,
          te.occurred_at AS date,
          te.kind AS kind,
          tl.action AS action,
          te.title AS title,
          CASE
            WHEN COALESCE(a.alias, '') != '' THEN a.alias
            ELSE COALESCE(a.title, '')
          END AS asset_name,
          COALESCE(h.name, '') AS holding_name,
          COALESCE(ca.name, '') AS cash_account_name,
          COALESCE(NULLIF(tl.currency_code, ''), h.currency_code, ca.currency_code, 'KRW') AS currency_code,
          CASE
            WHEN ABS(COALESCE(tl.realized_pnl, 0)) > 0 THEN tl.realized_pnl
            WHEN ABS(COALESCE(tl.gross_amount, 0)) > 0 THEN tl.gross_amount
            ELSE COALESCE(tl.cash_delta, 0)
          END AS amount
        FROM transaction_lines tl
        INNER JOIN transaction_events te
          ON te.id = tl.event_id
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('snapshot_restore', 'history_display')
        LEFT JOIN holdings h
          ON h.id = tl.holding_id
        LEFT JOIN cash_accounts ca
          ON ca.id = tl.cash_account_id
        LEFT JOIN assets a
          ON a.id = COALESCE(tl.asset_id, h.asset_id, ca.asset_id)
        WHERE tl.deleted_at IS NULL
          $dateWhere
          $actionWhere
          $holdingWhere
        ORDER BY
          SUBSTR(REPLACE(te.occurred_at, '.', '-'), 1, 10) DESC,
          te.id DESC,
          tl.sort_order ASC,
          tl.id ASC
      ''',
      variables: [
        ..._ledgerDateVariables(from: from, to: to),
        if (action != null) Variable.withString(action),
        if (holdingId != null) Variable.withInt(holdingId),
      ],
      readsFrom: {
        transactionEvents,
        transactionLines,
        holdings,
        cashAccounts,
        assets,
      },
    ).get();

    return rows
        .map(
          (row) => LedgerPerformanceEventRecord(
            eventId: row.read<int>('event_id'),
            lineId: row.read<int>('line_id'),
            date: row.read<String>('date'),
            kind: row.read<String>('kind'),
            action: row.read<String>('action'),
            title: row.read<String>('title'),
            assetName: row.read<String>('asset_name'),
            holdingName: row.read<String>('holding_name'),
            cashAccountName: row.read<String>('cash_account_name'),
            currencyCode: row.read<String>('currency_code'),
            amount: row.read<double>('amount'),
          ),
        )
        .toList(growable: false);
  }

  Future<void> _insertLegacyInvestmentLedger({
    required Map<int, Holding> holdingById,
    required Map<int, CashAccount> cashAccountById,
    required bool markDirty,
    Set<int>? holdingIds,
  }) async {
    final rows =
        await (select(transactions)
              ..where(
                (table) =>
                    table.deletedAt.isNull() &
                    (holdingIds == null
                        ? const Constant(true)
                        : table.holdingId.isIn(holdingIds.toList())),
              )
              ..orderBy([
                (table) => OrderingTerm.asc(table.holdingId),
                (table) => OrderingTerm.asc(table.date),
                (table) => OrderingTerm.asc(table.sortOrder),
                (table) => OrderingTerm.asc(table.id),
              ]))
            .get();

    final quantityByHoldingId = <int, double>{};
    final costByHoldingId = <int, double>{};

    for (final row in rows) {
      final holdingId = row.holdingId;
      final holding = holdingId == null ? null : holdingById[holdingId];
      final normalizedType = _normalizeTransactionType(row.type);
      final eventKind = switch (normalizedType) {
        '초기' => 'opening_balance',
        '매수' || '매도' => 'trade',
        '배당' || '이자' => 'income',
        _ => 'adjustment',
      };
      final timestamp = _syncTimestamp();
      final eventId = await into(transactionEvents).insert(
        TransactionEventsCompanion.insert(
          clientId: Value(_uuid.v4()),
          dirty: Value(markDirty),
          lastModifiedAt: markDirty ? Value(timestamp) : const Value.absent(),
          occurredAt: row.date,
          kind: eventKind,
          title: Value(row.name),
          source: const Value('legacy'),
          flowCategory: const Value(TransactionFlowCategory.internal),
          legacySourceTable: const Value('transactions'),
          legacySourceId: Value(row.id),
          sortOrder: Value(row.sortOrder),
        ),
      );

      final unitPrice = _parseTransactionNumber(row.amount).abs();
      final quantityValue = _parseTransactionNumber(row.quantity).abs();
      final grossAmount = normalizedType == '배당' || normalizedType == '이자'
          ? unitPrice
          : unitPrice * quantityValue;
      final currentQuantity = quantityByHoldingId[holdingId] ?? 0;
      final currentCost = costByHoldingId[holdingId] ?? 0;
      final averageCost = currentQuantity <= 0
          ? 0.0
          : currentCost / currentQuantity;

      var quantityDelta = 0.0;
      var costBasisDelta = 0.0;
      var realizedPnl = 0.0;
      final action = switch (normalizedType) {
        '초기' => 'opening_quantity',
        '매수' => 'buy',
        '매도' => 'sell',
        '배당' => 'dividend',
        '이자' => 'interest',
        _ => 'adjustment',
      };

      switch (normalizedType) {
        case '초기':
        case '매수':
          quantityDelta = quantityValue;
          costBasisDelta = grossAmount;
          quantityByHoldingId[holdingId ?? -1] =
              currentQuantity + quantityDelta;
          costByHoldingId[holdingId ?? -1] = currentCost + costBasisDelta;
          break;
        case '매도':
          final sellQuantity = quantityValue
              .clamp(0.0, currentQuantity)
              .toDouble();
          quantityDelta = -sellQuantity;
          costBasisDelta = -(averageCost * sellQuantity);
          realizedPnl = (unitPrice - averageCost) * sellQuantity;
          final nextQuantity = currentQuantity + quantityDelta;
          quantityByHoldingId[holdingId ?? -1] =
              isEffectivelyZeroQuantity(nextQuantity) ? 0 : nextQuantity;
          costByHoldingId[holdingId ??
              -1] = isEffectivelyZeroQuantity(nextQuantity)
              ? 0
              : currentCost + costBasisDelta;
          break;
      }

      await into(transactionLines).insert(
        TransactionLinesCompanion.insert(
          eventId: eventId,
          assetId: Value(row.assetId),
          holdingId: Value(holdingId),
          clientId: Value(_uuid.v4()),
          dirty: Value(markDirty),
          lastModifiedAt: markDirty ? Value(timestamp) : const Value.absent(),
          legacySourceTable: const Value('transactions'),
          legacySourceId: Value(row.id),
          action: action,
          currencyCode: Value(holding?.currencyCode ?? 'KRW'),
          quantityDelta: Value(quantityDelta),
          cashDelta: const Value(0),
          unitPrice: Value(unitPrice),
          grossAmount: Value(grossAmount),
          costBasisDelta: Value(costBasisDelta),
          costBasisSourceDelta: _costBasisSourceDeltaValue(
            currencyCode: holding?.currencyCode ?? 'KRW',
            costBasisDelta: costBasisDelta,
          ),
          realizedPnl: Value(realizedPnl),
          sortOrder: const Value(0),
        ),
      );

      final settlementRow = await _findLegacySettlementCashTransaction(row.id);
      if (settlementRow != null) {
        final cashAccount = cashAccountById[settlementRow.cashAccountId];
        await into(transactionLines).insert(
          TransactionLinesCompanion.insert(
            eventId: eventId,
            assetId: Value(settlementRow.assetId),
            cashAccountId: Value(settlementRow.cashAccountId),
            clientId: Value(_uuid.v4()),
            dirty: Value(markDirty),
            lastModifiedAt: markDirty ? Value(timestamp) : const Value.absent(),
            legacySourceTable: const Value('cash_transactions'),
            legacySourceId: Value(settlementRow.id),
            action: 'settlement',
            currencyCode: Value(cashAccount?.currencyCode ?? 'KRW'),
            cashDelta: Value(
              _cashTransactionBalanceDelta(
                type: settlementRow.type,
                amount: settlementRow.amount,
              ),
            ),
            grossAmount: Value(
              _parseTransactionNumber(settlementRow.amount).abs(),
            ),
            sortOrder: const Value(1),
          ),
        );
      }
    }
  }

  Future<CashTransaction?> _findLegacySettlementCashTransaction(
    int transactionId,
  ) async {
    return (select(cashTransactions)
          ..where(
            (table) =>
                (table.linkedTransactionId.equals(-transactionId) |
                    table.linkedTransactionId.equals(transactionId)) &
                table.deletedAt.isNull(),
          )
          ..limit(1))
        .getSingleOrNull();
  }

  Future<void> _insertLegacyCashLedger({
    required Map<int, CashAccount> cashAccountById,
    required bool markDirty,
  }) async {
    final rows =
        await (select(cashTransactions)
              ..where((table) => table.deletedAt.isNull())
              ..orderBy([
                (table) => OrderingTerm.asc(table.date),
                (table) => OrderingTerm.asc(table.sortOrder),
                (table) => OrderingTerm.asc(table.id),
              ]))
            .get();

    final investmentIds = (await select(
      transactions,
    ).get()).map((row) => row.id).toSet();
    final cashTransactionIds = rows.map((row) => row.id).toSet();
    final processedCashIds = <int>{};

    for (final row in rows) {
      if (processedCashIds.contains(row.id)) continue;
      if (_isLegacyInvestmentSettlement(
        row,
        investmentIds,
        cashTransactionIds,
      )) {
        continue;
      }

      final normalizedType = _normalizeTransactionType(row.type);
      CashTransaction? linkedRow;
      if (row.linkedTransactionId != null) {
        for (final candidate in rows) {
          if (candidate.id == row.linkedTransactionId) {
            linkedRow = candidate;
            break;
          }
        }
      }
      if (normalizedType == '입금' && linkedRow != null) {
        final linkedType = _normalizeTransactionType(linkedRow.type);
        if (linkedType == '이체' || linkedType == '환전') {
          continue;
        }
      }
      final isOutgoingPair =
          (normalizedType == '이체' || normalizedType == '환전') &&
          linkedRow != null;
      final eventKind = switch (normalizedType) {
        '이체' => 'cash_transfer',
        '환전' => 'fx_exchange',
        '입금' || '출금' => 'cash_flow',
        _ => 'adjustment',
      };
      final timestamp = _syncTimestamp();
      final eventId = await into(transactionEvents).insert(
        TransactionEventsCompanion.insert(
          clientId: Value(_uuid.v4()),
          dirty: Value(markDirty),
          lastModifiedAt: markDirty ? Value(timestamp) : const Value.absent(),
          occurredAt: row.date,
          kind: eventKind,
          title: Value(row.name),
          source: const Value('legacy'),
          flowCategory: Value(
            isOutgoingPair
                ? TransactionFlowCategory.internal
                : _transactionFlowCategoryForCashType(normalizedType),
          ),
          legacySourceTable: const Value('cash_transactions'),
          legacySourceId: Value(row.id),
          sortOrder: Value(row.sortOrder),
        ),
      );

      await _insertLegacyCashLedgerLine(
        eventId: eventId,
        row: row,
        action: switch (normalizedType) {
          '입금' => isOutgoingPair ? 'transfer_in' : 'deposit',
          '출금' => 'withdrawal',
          '이체' => 'transfer_out',
          '환전' => 'fx_out',
          _ => 'adjustment',
        },
        cashAccountById: cashAccountById,
        sortOrder: 0,
        markDirty: markDirty,
        timestamp: timestamp,
      );
      processedCashIds.add(row.id);

      if (linkedRow != null &&
          !_isLegacyInvestmentSettlement(
            linkedRow,
            investmentIds,
            cashTransactionIds,
          )) {
        await _insertLegacyCashLedgerLine(
          eventId: eventId,
          row: linkedRow,
          action: normalizedType == '환전' ? 'fx_in' : 'transfer_in',
          cashAccountById: cashAccountById,
          sortOrder: 1,
          markDirty: markDirty,
          timestamp: timestamp,
        );
        processedCashIds.add(linkedRow.id);
      }
    }
  }

  bool _isLegacyInvestmentSettlement(
    CashTransaction row,
    Set<int> investmentTransactionIds,
    Set<int> cashTransactionIds,
  ) {
    final linkedId = row.linkedTransactionId;
    if (linkedId == null) return false;
    if (linkedId < 0) {
      return investmentTransactionIds.contains(linkedId.abs());
    }
    if (cashTransactionIds.contains(linkedId)) return false;
    return investmentTransactionIds.contains(linkedId.abs());
  }

  Future<void> _insertLegacyCashLedgerLine({
    required int eventId,
    required CashTransaction row,
    required String action,
    required Map<int, CashAccount> cashAccountById,
    required int sortOrder,
    required bool markDirty,
    required String timestamp,
  }) async {
    final cashAccount = cashAccountById[row.cashAccountId];
    final amountValue = _parseTransactionNumber(row.amount).abs();
    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(row.assetId),
        cashAccountId: Value(row.cashAccountId),
        clientId: Value(_uuid.v4()),
        dirty: Value(markDirty),
        lastModifiedAt: markDirty ? Value(timestamp) : const Value.absent(),
        legacySourceTable: const Value('cash_transactions'),
        legacySourceId: Value(row.id),
        action: action,
        currencyCode: Value(cashAccount?.currencyCode ?? 'KRW'),
        cashDelta: Value(
          _cashTransactionBalanceDelta(type: row.type, amount: row.amount),
        ),
        grossAmount: Value(amountValue),
        sortOrder: Value(sortOrder),
      ),
    );
  }

  Future<void> _insertLedgerForLegacyCashTransaction({
    required int cashTransactionId,
    required bool markDirty,
  }) async {
    final row =
        await (select(cashTransactions)..where(
              (table) =>
                  table.id.equals(cashTransactionId) & table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (row == null) return;

    final cashAccountById = {
      for (final account in await select(cashAccounts).get())
        account.id: account,
    };
    final normalizedType = _normalizeTransactionType(row.type);
    final eventKind = switch (normalizedType) {
      '이체' => 'cash_transfer',
      '환전' => 'fx_exchange',
      '입금' || '출금' => 'cash_flow',
      _ => 'adjustment',
    };
    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: Value(markDirty),
        lastModifiedAt: markDirty ? Value(timestamp) : const Value.absent(),
        occurredAt: row.date,
        kind: eventKind,
        title: Value(row.name),
        source: const Value('legacy'),
        flowCategory: Value(
          _transactionFlowCategoryForCashType(normalizedType),
        ),
        legacySourceTable: const Value('cash_transactions'),
        legacySourceId: Value(row.id),
        sortOrder: Value(row.sortOrder),
      ),
    );

    await _insertLegacyCashLedgerLine(
      eventId: eventId,
      row: row,
      action: switch (normalizedType) {
        '입금' => 'deposit',
        '출금' => 'withdrawal',
        '이체' => 'transfer_out',
        '환전' => 'fx_out',
        _ => 'adjustment',
      },
      cashAccountById: cashAccountById,
      sortOrder: 0,
      markDirty: markDirty,
      timestamp: timestamp,
    );
    await _normalizeLedgerTransactionNames(eventId);
  }

  Future<void> _insertLedgerForLegacyCashPair({
    required int sourceCashTransactionId,
    required bool markDirty,
  }) async {
    final sourceRow =
        await (select(cashTransactions)..where(
              (table) =>
                  table.id.equals(sourceCashTransactionId) &
                  table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (sourceRow == null) return;
    final linkedId = sourceRow.linkedTransactionId;
    final linkedRow = linkedId == null
        ? null
        : await (select(cashTransactions)..where(
                (table) => table.id.equals(linkedId) & table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
    if (linkedRow == null) {
      await _insertLedgerForLegacyCashTransaction(
        cashTransactionId: sourceCashTransactionId,
        markDirty: markDirty,
      );
      return;
    }

    final normalizedType = _normalizeTransactionType(sourceRow.type);
    final eventKind = switch (normalizedType) {
      '이체' => 'cash_transfer',
      '환전' => 'fx_exchange',
      _ => 'adjustment',
    };
    final cashAccountById = {
      for (final account in await select(cashAccounts).get())
        account.id: account,
    };
    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: Value(markDirty),
        lastModifiedAt: markDirty ? Value(timestamp) : const Value.absent(),
        occurredAt: sourceRow.date,
        kind: eventKind,
        title: Value(sourceRow.name),
        source: const Value('legacy'),
        flowCategory: const Value(TransactionFlowCategory.internal),
        legacySourceTable: const Value('cash_transactions'),
        legacySourceId: Value(sourceRow.id),
        sortOrder: Value(sourceRow.sortOrder),
      ),
    );

    await _insertLegacyCashLedgerLine(
      eventId: eventId,
      row: sourceRow,
      action: normalizedType == '환전' ? 'fx_out' : 'transfer_out',
      cashAccountById: cashAccountById,
      sortOrder: 0,
      markDirty: markDirty,
      timestamp: timestamp,
    );
    await _insertLegacyCashLedgerLine(
      eventId: eventId,
      row: linkedRow,
      action: normalizedType == '환전' ? 'fx_in' : 'transfer_in',
      cashAccountById: cashAccountById,
      sortOrder: 1,
      markDirty: markDirty,
      timestamp: timestamp,
    );
    await _normalizeLedgerTransactionNames(eventId);
  }

  Future<int> _createLedgerCashFlowWithLegacyMirror({
    required int assetId,
    required int cashAccountId,
    required String date,
    required String type,
    required String name,
    required String amount,
    required int sortOrder,
  }) async {
    final normalizedType = _normalizeTransactionType(type);
    final cashAccount = await (select(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).getSingleOrNull();
    if (cashAccount == null) {
      throw StateError('현금 계좌를 찾을 수 없습니다.');
    }
    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        occurredAt: date,
        kind: normalizedType == '이자' ? 'income' : 'cash_flow',
        title: Value(name),
        source: const Value('ledger'),
        flowCategory: Value(
          _transactionFlowCategoryForCashType(normalizedType),
        ),
        sortOrder: Value(sortOrder),
      ),
    );

    final cashDelta = _cashTransactionBalanceDelta(
      type: normalizedType,
      amount: amount,
    );
    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(assetId),
        cashAccountId: Value(cashAccountId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: switch (normalizedType) {
          '입금' => 'deposit',
          '출금' => 'withdrawal',
          '이자' => 'interest',
          _ => 'adjustment',
        },
        currencyCode: Value(cashAccount.currencyCode),
        cashDelta: Value(cashDelta),
        grossAmount: Value(_parseTransactionNumber(amount).abs()),
        sortOrder: const Value(0),
      ),
    );

    await _recalculateCashAccountFromLedgerLines(cashAccountId);
    return eventId;
  }

  Future<int> _createRecordOnlyCashFlow({
    required int assetId,
    required int cashAccountId,
    required String date,
    required String type,
    required String name,
    required String amount,
    required int sortOrder,
  }) async {
    final normalizedType = _normalizeTransactionType(type);
    final cashAccount = await (select(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).getSingleOrNull();
    if (cashAccount == null) {
      throw StateError('현금 계좌를 찾을 수 없습니다.');
    }

    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        occurredAt: date,
        kind: 'record_only',
        title: Value(name),
        source: const Value('record_only'),
        flowCategory: Value(
          _transactionFlowCategoryForCashType(normalizedType),
        ),
        sortOrder: Value(sortOrder),
      ),
    );

    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(assetId),
        cashAccountId: Value(cashAccountId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: switch (normalizedType) {
          '입금' => 'deposit',
          '출금' => 'withdrawal',
          '이자' => 'interest',
          '이체' => 'transfer_out',
          '환전' => 'fx_out',
          _ => 'adjustment',
        },
        currencyCode: Value(cashAccount.currencyCode),
        cashDelta: const Value(0),
        grossAmount: Value(_parseTransactionNumber(amount).abs()),
        sortOrder: const Value(0),
      ),
    );
    return eventId;
  }

  Future<int> _createLedgerCashTransferWithLegacyMirror({
    required int sourceAssetId,
    required int sourceCashAccountId,
    required int targetCashAccountId,
    required String date,
    required String name,
    required double amount,
    required int sourceSortOrder,
    required int targetSortOrder,
  }) async {
    final sourceAccount =
        await (select(cashAccounts)..where(
              (table) =>
                  table.id.equals(sourceCashAccountId) &
                  table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    final targetAccount =
        await (select(cashAccounts)..where(
              (table) =>
                  table.id.equals(targetCashAccountId) &
                  table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (sourceAccount == null || targetAccount == null) {
      throw StateError('현금 계좌를 찾을 수 없습니다.');
    }

    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        occurredAt: date,
        kind: 'cash_transfer',
        title: Value(name),
        source: const Value('ledger'),
        flowCategory: const Value(TransactionFlowCategory.internal),
        sortOrder: Value(sourceSortOrder),
      ),
    );

    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(sourceAssetId),
        cashAccountId: Value(sourceCashAccountId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: 'transfer_out',
        currencyCode: Value(sourceAccount.currencyCode),
        cashDelta: Value(-amount),
        grossAmount: Value(amount),
        sortOrder: const Value(0),
      ),
    );
    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(targetAccount.assetId),
        cashAccountId: Value(targetCashAccountId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: 'transfer_in',
        currencyCode: Value(targetAccount.currencyCode),
        cashDelta: Value(amount),
        grossAmount: Value(amount),
        sortOrder: const Value(1),
      ),
    );

    await _recalculateCashAccountFromLedgerLines(sourceCashAccountId);
    await _recalculateCashAccountFromLedgerLines(targetCashAccountId);
    return eventId;
  }

  Future<int> _createLedgerFxExchangeWithLegacyMirror({
    required int sourceAssetId,
    required int sourceCashAccountId,
    required int targetCashAccountId,
    required String date,
    required String name,
    required double sourceAmount,
    required double targetAmount,
    required double exchangeRate,
    required int sourceSortOrder,
    required int targetSortOrder,
  }) async {
    final sourceAccount =
        await (select(cashAccounts)..where(
              (table) =>
                  table.id.equals(sourceCashAccountId) &
                  table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    final targetAccount =
        await (select(cashAccounts)..where(
              (table) =>
                  table.id.equals(targetCashAccountId) &
                  table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (sourceAccount == null || targetAccount == null) {
      throw StateError('현금 계좌를 찾을 수 없습니다.');
    }

    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        occurredAt: date,
        kind: 'fx_exchange',
        title: Value(name),
        source: const Value('ledger'),
        flowCategory: const Value(TransactionFlowCategory.internal),
        sortOrder: Value(sourceSortOrder),
      ),
    );

    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(sourceAssetId),
        cashAccountId: Value(sourceCashAccountId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: 'fx_out',
        currencyCode: Value(sourceAccount.currencyCode),
        cashDelta: Value(-sourceAmount),
        grossAmount: Value(sourceAmount),
        fxRate: Value(exchangeRate),
        sortOrder: const Value(0),
      ),
    );
    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(targetAccount.assetId),
        cashAccountId: Value(targetCashAccountId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: 'fx_in',
        currencyCode: Value(targetAccount.currencyCode),
        cashDelta: Value(targetAmount),
        grossAmount: Value(targetAmount),
        fxRate: Value(exchangeRate),
        sortOrder: const Value(1),
      ),
    );

    await _recalculateCashAccountFromLedgerLines(sourceCashAccountId);
    await _recalculateCashAccountFromLedgerLines(targetCashAccountId);
    return eventId;
  }

  Future<int> _createLedgerInvestmentWithLegacyMirror({
    required int assetId,
    required int holdingId,
    required String date,
    required String type,
    required String name,
    required String amount,
    required String quantity,
    required int sortOrder,
    double? manualRealizedProfitAmount,
    double? tradeFxRate,
    int? incomeCashAccountId,
  }) async {
    final holding = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holding == null) {
      throw StateError('보유 항목을 찾을 수 없습니다.');
    }

    final normalizedType = _normalizeTransactionType(type);
    if (holding.currencyCode == 'USD' &&
        normalizedType == '매수' &&
        (tradeFxRate == null || tradeFxRate <= 0)) {
      throw StateError('USD 매수 거래는 매수 환율을 0보다 크게 입력해야 합니다.');
    }
    final averageCostBasis = holding.currencyCode == 'USD'
        ? holding.averagePriceSource
        : holding.averagePrice;
    final normalizedValues = _normalizedTransactionValues(
      type: normalizedType,
      amount: amount,
      quantity: quantity,
      averageCostBasis: averageCostBasis,
      manualRealizedProfitAmount: manualRealizedProfitAmount,
    );
    final eventKind = switch (normalizedType) {
      '초기' => 'opening_balance',
      '매수' || '매도' => 'trade',
      '배당' || '이자' => 'income',
      _ => 'adjustment',
    };
    final action = switch (normalizedType) {
      '초기' => 'opening_quantity',
      '매수' => 'buy',
      '매도' => 'sell',
      '배당' => 'dividend',
      '이자' => 'interest',
      _ => 'adjustment',
    };
    final quantityDelta = normalizedType == '매도'
        ? -normalizedValues.quantityValue
        : (normalizedType == '초기' || normalizedType == '매수'
              ? normalizedValues.quantityValue
              : 0.0);
    final isUsdHolding = holding.currencyCode == 'USD';
    final effectiveTradeFxRate =
        tradeFxRate ??
        (holding.averagePurchaseFxRate > 0 ? holding.averagePurchaseFxRate : 1);
    final fxRateForLine = normalizedType == '매수'
        ? (isUsdHolding ? tradeFxRate : 1.0)
        : null;
    final averagePriceKrw = _holdingAveragePriceKrw(holding);
    final costBasisDelta = switch (normalizedType) {
      '초기' || '매수' =>
        isUsdHolding
            ? normalizedValues.grossAmount * effectiveTradeFxRate
            : normalizedValues.grossAmount,
      '매도' =>
        isUsdHolding
            ? -(averagePriceKrw * normalizedValues.quantityValue)
            : -(normalizedValues.grossAmount -
                  normalizedValues.realizedProfitAmount),
      _ => 0.0,
    };
    final costBasisSourceDelta = switch (normalizedType) {
      '초기' || '매수' => normalizedValues.grossAmount,
      '매도' =>
        -(normalizedValues.grossAmount - normalizedValues.realizedProfitAmount),
      _ => 0.0,
    };
    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        occurredAt: date,
        kind: eventKind,
        title: Value(name),
        source: const Value('ledger'),
        flowCategory: const Value(TransactionFlowCategory.internal),
        sortOrder: Value(sortOrder),
      ),
    );

    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(assetId),
        holdingId: Value(holdingId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: action,
        currencyCode: Value(holding.currencyCode),
        quantityDelta: Value(quantityDelta),
        cashDelta: const Value(0),
        unitPrice: Value(normalizedValues.unitPrice),
        grossAmount: Value(normalizedValues.grossAmount),
        costBasisDelta: Value(costBasisDelta),
        costBasisSourceDelta: Value(
          isUsdHolding ? costBasisSourceDelta : costBasisDelta,
        ),
        realizedPnl: Value(normalizedValues.realizedProfitAmount),
        realizedPnlSource: Value(normalizedValues.realizedProfitSource),
        fxRate: Value(fxRateForLine),
        sortOrder: const Value(0),
      ),
    );

    if (incomeCashAccountId != null && eventKind != 'income') {
      throw StateError('입금 계좌는 배당·이자 거래에만 지정할 수 있습니다.');
    }
    if (incomeCashAccountId != null ||
        _shouldSyncHoldingTransactionWithCash(normalizedType)) {
      final cashAccountId =
          incomeCashAccountId ??
          await _ensureSettlementCashAccount(
            assetId: assetId,
            currencyCode: holding.currencyCode,
          );
      final cashAccount = await (select(
        cashAccounts,
      )..where((table) => table.id.equals(cashAccountId))).getSingleOrNull();
      if (cashAccount == null ||
          cashAccount.deletedAt != null ||
          cashAccount.currencyCode != holding.currencyCode) {
        throw StateError('종목과 같은 통화의 현금 계좌를 선택해 주세요.');
      }
      final settlementAmount = eventKind == 'income'
          ? normalizedValues.grossAmount
          : _tradeSettlementAmount(amount: amount, quantity: quantity);
      final cashDelta = normalizedType == '매수'
          ? -settlementAmount
          : settlementAmount;
      await into(transactionLines).insert(
        TransactionLinesCompanion.insert(
          eventId: eventId,
          assetId: Value(cashAccount.assetId),
          cashAccountId: Value(cashAccountId),
          clientId: Value(_uuid.v4()),
          dirty: const Value(true),
          lastModifiedAt: Value(timestamp),
          action: 'settlement',
          currencyCode: Value(cashAccount.currencyCode),
          cashDelta: Value(cashDelta),
          grossAmount: Value(settlementAmount.abs()),
          sortOrder: const Value(1),
        ),
      );
      await _recalculateCashAccountFromLedgerLines(cashAccountId);
    }

    await _recalculateHoldingFromLedgerLines(holdingId, zeroWhenNoLines: true);
    return eventId;
  }

  Future<int> _createRecordOnlyInvestment({
    required int assetId,
    required int holdingId,
    required String date,
    required String type,
    required String name,
    required String amount,
    required String quantity,
    required int sortOrder,
    double? manualRealizedProfitAmount,
    double? tradeFxRate,
  }) async {
    final holding = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holding == null) {
      throw StateError('보유 항목을 찾을 수 없습니다.');
    }

    final normalizedType = _normalizeTransactionType(type);
    if (holding.currencyCode == 'USD' &&
        normalizedType == '매수' &&
        tradeFxRate != null &&
        tradeFxRate <= 0) {
      throw StateError('USD 매수 거래는 매수 환율을 0보다 크게 입력해야 합니다.');
    }
    final normalizedValues = _normalizedTransactionValues(
      type: normalizedType,
      amount: amount,
      quantity: quantity,
      averageCostBasis: holding.currencyCode == 'USD'
          ? holding.averagePriceSource
          : holding.averagePrice,
      manualRealizedProfitAmount: manualRealizedProfitAmount,
    );
    final action = switch (normalizedType) {
      '초기' => 'opening_quantity',
      '매수' => 'buy',
      '매도' => 'sell',
      '배당' => 'dividend',
      '이자' => 'interest',
      _ => 'adjustment',
    };
    final displayQuantityDelta = switch (normalizedType) {
      '매도' => -normalizedValues.quantityValue,
      '초기' || '매수' => normalizedValues.quantityValue,
      _ => 0.0,
    };
    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        occurredAt: date,
        kind: 'record_only',
        title: Value(name),
        source: const Value('record_only'),
        flowCategory: const Value(TransactionFlowCategory.internal),
        sortOrder: Value(sortOrder),
      ),
    );

    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(assetId),
        holdingId: Value(holdingId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: action,
        currencyCode: Value(holding.currencyCode),
        quantityDelta: Value(displayQuantityDelta),
        cashDelta: const Value(0),
        unitPrice: Value(normalizedValues.unitPrice),
        grossAmount: Value(normalizedValues.grossAmount),
        costBasisDelta: const Value(0),
        costBasisSourceDelta: const Value(0),
        realizedPnl: Value(normalizedValues.realizedProfitAmount),
        realizedPnlSource: Value(normalizedValues.realizedProfitSource),
        fxRate: Value(
          normalizedType == '매수'
              ? (holding.currencyCode == 'USD' ? tradeFxRate : 1.0)
              : null,
        ),
        sortOrder: const Value(0),
      ),
    );
    return eventId;
  }

  Future<Map<int, List<TransactionItem>>>
  _fetchLedgerInvestmentTransactionsByHoldingId({int? holdingId}) async {
    final rows = await customSelect(
      '''
        SELECT
          tl.id AS line_id,
          te.id AS event_id,
          te.client_id AS event_client_id,
          tl.id AS ledger_line_id,
          COALESCE(te.kind, 'adjustment') AS ledger_kind,
          te.related_move_client_id,
          EXISTS (SELECT 1 FROM transaction_events undo
            WHERE undo.related_move_client_id = te.client_id AND undo.kind = 'holding_reversal'
              AND undo.deleted_at IS NULL) AS move_reversed,
          COALESCE(te.source, 'manual') AS ledger_source,
          COALESCE(te.flow_category, 'internal') AS flow_category,
          te.legacy_source_id AS legacy_source_id,
          te.legacy_source_table AS event_legacy_source_table,
          tl.legacy_source_table AS line_legacy_source_table,
          tl.legacy_source_id AS line_legacy_source_id,
          tl.asset_id AS asset_id,
          COALESCE(NULLIF(a.alias, ''), a.title) AS asset_title,
          tl.holding_id AS holding_id,
          COALESCE(te.occurred_at, '') AS date,
          te.last_modified_at AS last_modified_at,
          COALESCE(tl.action, 'adjustment') AS action,
          COALESCE(te.title, '') AS name,
          te.memo AS memo,
          COALESCE(tl.unit_price, 0) AS unit_price,
          COALESCE(tl.gross_amount, 0) AS gross_amount,
          ABS(COALESCE(tl.quantity_delta, 0)) AS quantity_value,
          COALESCE((
            SELECT SUM(settlement.cash_delta)
            FROM transaction_lines settlement
            WHERE settlement.event_id = te.id
              AND settlement.deleted_at IS NULL
              AND settlement.action = 'settlement'
          ), COALESCE(tl.cash_delta, 0)) AS cash_flow_amount,
          COALESCE(tl.realized_pnl, 0) AS realized_profit_amount,
          COALESCE(tl.realized_pnl_source, 'auto') AS realized_profit_source,
          CASE WHEN te.kind = 'income' THEN (
            SELECT -s.cash_account_id FROM transaction_lines s WHERE s.event_id = te.id
              AND s.deleted_at IS NULL AND s.action = 'settlement' LIMIT 1
          ) END AS income_account,
          source_holding.id AS move_source_holding_id,
          source_holding.client_id AS move_source_client_id,
          tl.fx_rate AS fx_rate,
          te.sort_order AS event_sort_order,
          tl.sort_order AS line_sort_order
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        LEFT JOIN assets a ON a.id = tl.asset_id
        LEFT JOIN transaction_lines move_source ON te.kind = 'holding_merge'
          AND move_source.event_id = te.id AND move_source.action = 'holding_merge_out'
          AND move_source.deleted_at IS NULL
        LEFT JOIN holdings source_holding ON source_holding.id = move_source.holding_id
          AND source_holding.deleted_at IS NULL
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source != 'snapshot_restore'
          AND tl.holding_id IS NOT NULL
          ${holdingId == null ? '' : 'AND tl.holding_id = ?'}
          AND tl.action IN (
            'buy',
            'sell',
            'dividend',
            'interest',
            'fee',
            'tax',
            'holding_move_in',
            'holding_split_out',
            'holding_split_in',
            'holding_merge_out',
            'holding_merge_in',
            'holding_reversal_out',
            'holding_reversal_in',
            'holding_return_out',
            'holding_return_in',
            'adjustment'
          )
          AND NOT (tl.action IN ('holding_reversal_out', 'holding_return_out')
            AND te.source = 'history_display')
        ORDER BY te.sort_order ASC, te.id ASC, tl.sort_order ASC, tl.id ASC
      ''',
      variables: [if (holdingId != null) Variable.withInt(holdingId)],
      readsFrom: {transactionEvents, transactionLines, assets, holdings},
    ).get();

    final result = <int, List<TransactionItem>>{};
    for (final row in rows) {
      final holdingId = row.read<int?>('holding_id');
      if (holdingId == null) continue;
      final action = row.read<String>('action');
      final unitPrice = row.read<double>('unit_price');
      final grossAmount = row.read<double>('gross_amount');
      final quantityValue = row.read<double>('quantity_value');
      final item = TransactionItem(
        id: row.read<int?>('legacy_source_id') ?? row.read<int>('event_id'),
        clientId: row.read<String?>('event_client_id'),
        assetId: row.read<int?>('asset_id'),
        assetTitle: row.read<String?>('asset_title'),
        holdingId: holdingId,
        date: row.read<String>('date'),
        lastModifiedAt: row.read<String?>('last_modified_at'),
        type: _ledgerInvestmentActionLabel(action),
        name: row.read<String>('name'),
        memo: row.read<String>('memo'),
        amount: _formatPlainNumber(
          _ledgerInvestmentDisplayAmount(
            action: action,
            unitPrice: unitPrice,
            grossAmount: grossAmount,
          ),
        ),
        quantity: formatPlainQuantity(quantityValue),
        unitPrice: unitPrice,
        quantityValue: quantityValue,
        grossAmount: grossAmount,
        cashFlowAmount: row.read<double>('cash_flow_amount'),
        counterpartyHoldingId: row.readNullable<int>('income_account'),
        moveSourceHoldingId: row.readNullable<int>('move_source_holding_id'),
        moveSourceHoldingClientId: row.readNullable<String>('move_source_client_id'),
        realizedProfitAmount: row.read<double>('realized_profit_amount'),
        realizedProfitSource: row.read<String>('realized_profit_source'),
        fxRate: row.read<double?>('fx_rate'),
        ledgerEventId: row.read<int>('event_id'),
        ledgerLineId: row.read<int>('ledger_line_id'),
        ledgerKind: row.read<String>('ledger_kind'),
        relatedMoveClientId: row.readNullable<String>('related_move_client_id'),
        moveReversed: row.read<int>('move_reversed') != 0,
        ledgerAction: action,
        flowCategory: TransactionFlowCategory.normalize(
          row.read<String?>('flow_category'),
        ),
        legacySourceTable:
            row.read<String?>('line_legacy_source_table') ??
            row.read<String?>('event_legacy_source_table'),
        legacySourceId:
            row.read<int?>('line_legacy_source_id') ??
            row.read<int?>('legacy_source_id'),
        includeInCalculations:
            row.read<String>('ledger_source') != 'record_only',
      );
      result.putIfAbsent(holdingId, () => <TransactionItem>[]).add(item);
    }

    return {
      for (final entry in result.entries)
        entry.key: List.unmodifiable(entry.value),
    };
  }

  Future<Map<int, List<TransactionItem>>>
  _fetchLedgerCashTransactionsByCashAccountId() async {
    final rows = await customSelect(
      '''
        SELECT
          tl.id AS line_id,
          te.id AS event_id,
          te.client_id AS event_client_id,
          tl.id AS ledger_line_id,
          COALESCE(te.kind, 'adjustment') AS ledger_kind,
          COALESCE(te.source, 'manual') AS ledger_source,
          COALESCE(te.flow_category, 'internal') AS flow_category,
          te.legacy_source_table AS event_legacy_source_table,
          te.legacy_source_id AS event_legacy_source_id,
          tl.legacy_source_table AS line_legacy_source_table,
          tl.legacy_source_id AS legacy_source_id,
          COALESCE(tl.asset_id, ca.asset_id) AS asset_id,
          tl.cash_account_id AS cash_account_id,
          COALESCE(te.occurred_at, '') AS date,
          te.last_modified_at AS last_modified_at,
          COALESCE(tl.action, 'adjustment') AS action,
          COALESCE(te.title, '') AS name,
          te.memo AS memo,
          COALESCE(tl.cash_delta, 0) AS cash_delta,
          ABS(COALESCE(tl.cash_delta, 0)) AS amount_value,
          COALESCE(tl.gross_amount, 0) AS gross_amount,
          te.sort_order AS event_sort_order,
          tl.sort_order AS line_sort_order
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        LEFT JOIN cash_accounts ca ON ca.id = tl.cash_account_id
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source != 'snapshot_restore'
          AND tl.cash_account_id IS NOT NULL
          AND tl.action IN (
            'opening_cash',
            'settlement',
            'deposit',
            'withdrawal',
            'transfer_out',
            'transfer_in',
            'fx_out',
            'fx_in',
            'dividend',
            'interest',
            'fee',
            'tax',
            'adjustment'
          )
        ORDER BY te.sort_order ASC, te.id ASC, tl.sort_order ASC, tl.id ASC
      ''',
      readsFrom: {transactionEvents, transactionLines, cashAccounts},
    ).get();

    final result = <int, List<TransactionItem>>{};
    for (final row in rows) {
      final cashAccountId = row.read<int?>('cash_account_id');
      if (cashAccountId == null) continue;
      final cashDelta = row.read<double>('cash_delta');
      final legacySourceId = row.read<int?>('legacy_source_id');
      final ledgerSource = row.read<String>('ledger_source');
      final item = TransactionItem(
        id: -(legacySourceId ?? row.read<int>('event_id')),
        clientId: row.read<String?>('event_client_id'),
        assetId: row.read<int?>('asset_id'),
        holdingId: -cashAccountId,
        date: row.read<String>('date'),
        lastModifiedAt: row.read<String?>('last_modified_at'),
        type:
            row.read<String>('ledger_kind') == 'income' &&
                row.read<String>('action') == 'settlement'
            ? '수입 입금'
            : _ledgerCashActionLabel(
                action: row.read<String>('action'),
                cashDelta: cashDelta,
              ),
        name: row.read<String>('name'),
        memo: row.read<String>('memo'),
        amount: _formatPlainNumber(
          ledgerSource == 'record_only'
              ? row.read<double>('gross_amount')
              : cashDelta,
        ),
        quantity: '',
        grossAmount: row.read<double>('amount_value'),
        cashFlowAmount: cashDelta,
        ledgerEventId: row.read<int>('event_id'),
        ledgerLineId: row.read<int>('ledger_line_id'),
        ledgerKind: row.read<String>('ledger_kind'),
        ledgerAction: row.read<String>('action'),
        flowCategory: TransactionFlowCategory.normalize(
          row.read<String?>('flow_category'),
        ),
        legacySourceTable:
            row.read<String?>('line_legacy_source_table') ??
            row.read<String?>('event_legacy_source_table'),
        legacySourceId:
            legacySourceId ?? row.read<int?>('event_legacy_source_id'),
        includeInCalculations: ledgerSource != 'record_only',
      );
      result.putIfAbsent(cashAccountId, () => <TransactionItem>[]).add(item);
    }

    return {
      for (final entry in result.entries)
        entry.key: List.unmodifiable(entry.value),
    };
  }

  Future<List<HoldingItem>> fetchHoldingsForMarketRefresh({
    String? clientId,
  }) async {
    final query =
        select(holdings).join([
          innerJoin(assets, assets.id.equalsExp(holdings.assetId)),
        ])..where(
          holdings.quantity.isBiggerThanValue(0) &
              holdings.deletedAt.isNull() &
              assets.deletedAt.isNull() &
              coalesce([
                holdings.instrumentAssetType,
                assets.assetType,
              ]).isIn(['주식', '펀드', '코인']),
        );
    if (clientId != null) query.where(holdings.clientId.equals(clientId));
    final rows = await query.get();
    return [
      for (final row in rows)
        _investmentHoldingItem(row.readTable(holdings), row.readTable(assets)),
    ];
  }

  Future<int> applyServerHoldingPrices(
    List<Map<String, dynamic>> prices, {
    required String ownerId,
    required bool Function() canApply,
    String? clientId,
  }) async {
    return transaction(() async {
      if (await localDataOwner() != ownerId || !canApply()) return 0;
      final remoteByClientId = {
        for (final price in prices)
          if (price['client_id'] is String) price['client_id'] as String: price,
      };
      var matched = 0;
      var priceChanged = false;
      for (final holding in await fetchHoldingsForMarketRefresh(
        clientId: clientId,
      )) {
        final remote = remoteByClientId[holding.clientId];
        final price = remote?['current_price'];
        final timestamp = remote?['market_updated_at'];
        final updatedAt = timestamp is String
            ? DateTime.tryParse(timestamp)
            : null;
        final previous = DateTime.tryParse(holding.marketUpdatedAt ?? '');
        if (holding.id == null ||
            remote == null ||
            price is! num ||
            !price.isFinite ||
            price <= 0 ||
            updatedAt == null ||
            (previous != null && updatedAt.isBefore(previous)) ||
            remote['symbol'] != holding.symbol.trim().toUpperCase() ||
            remote['currency_code'] !=
                holding.currencyCode.trim().toUpperCase() ||
            remote['exchange_code'] !=
                holding.exchangeCode.trim().toUpperCase()) {
          continue;
        }
        matched++;
        if (previous == updatedAt && holding.currentPrice == price) continue;
        await (update(
          holdings,
        )..where((row) => row.id.equals(holding.id!))).write(
          HoldingsCompanion(
            currentPrice: Value(price.toDouble()),
            marketUpdatedAt: Value(updatedAt.toUtc().toIso8601String()),
          ),
        );
        priceChanged = priceChanged || holding.currentPrice != price;
      }
      if (priceChanged) await refreshTodaySnapshot();
      if (!canApply()) throw StateError('Account changed during price refresh');
      return matched;
    });
  }

  HoldingItem _investmentHoldingItem(
    Holding holdingRow,
    Asset assetRow, {
    double usdKrwRate = 1,
    List<TransactionItem> transactions = const [],
  }) {
    return HoldingItem(
      id: holdingRow.id,
      clientId: holdingRow.clientId,
      assetId: holdingRow.assetId,
      assetTitle: assetRow.alias.isEmpty ? assetRow.title : assetRow.alias,
      assetType: holdingRow.instrumentAssetType ?? assetRow.assetType,
      isHidden: holdingRow.hidden,
      currencyCode: holdingRow.currencyCode,
      exchangeRate: holdingRow.currencyCode == 'USD' ? usdKrwRate : 1.0,
      marketUpdatedAt: holdingRow.marketUpdatedAt,
      exchangeCode: holdingRow.exchangeCode,
      name: holdingRow.name,
      symbol: holdingRow.symbol,
      quantity: holdingRow.quantity,
      averagePrice: holdingRow.averagePrice,
      averagePriceSource: holdingRow.averagePriceSource,
      currentPrice: holdingRow.currentPrice,
      note: holdingRow.note,
      transactions: transactions,
    );
  }

  Future<List<AssetItem>> fetchAssets({bool includeClosed = false}) async {
    final usdKrwRate = await fetchLatestExchangeRate() ?? 1.0;
    final assetRows =
        await (select(assets)
              ..where(
                (table) => includeClosed
                    ? table.deletedAt.isNull()
                    : table.deletedAt.isNull() & table.closedAt.isNull(),
              )
              ..orderBy([(table) => OrderingTerm.asc(table.sortOrder)]))
            .get();
    final holdingRows =
        await (select(holdings)
              ..where((table) => table.deletedAt.isNull())
              ..orderBy([(table) => OrderingTerm.asc(table.sortOrder)]))
            .get();
    final ledgerHoldingTransactions =
        await _fetchLedgerInvestmentTransactionsByHoldingId();
    final cashAccountRows =
        await (select(cashAccounts)
              ..where((table) => table.deletedAt.isNull())
              ..orderBy([
                (table) => OrderingTerm.asc(table.sortOrder),
                (table) => OrderingTerm.asc(table.id),
              ]))
            .get();
    final ledgerCashTransactions =
        await _fetchLedgerCashTransactionsByCashAccountId();

    return assetRows.map((assetRow) {
      final investmentHoldings = holdingRows
          .where((holding) => holding.assetId == assetRow.id)
          .map((holdingRow) {
            final holdingTransactions =
                ledgerHoldingTransactions[holdingRow.id] ??
                const <TransactionItem>[];

            return _investmentHoldingItem(
              holdingRow,
              assetRow,
              usdKrwRate: usdKrwRate,
              transactions: holdingTransactions,
            );
          })
          .toList(growable: false);

      final cashHoldings = cashAccountRows
          .where((row) => row.assetId == assetRow.id)
          .map((row) {
            final cashAccountId = row.id;
            final holdingTransactions =
                ledgerCashTransactions[cashAccountId] ??
                const <TransactionItem>[];
            final balance = row.balance;
            final currencyCode = row.currencyCode;
            final cashPurchaseUnitPrice = currencyCode == 'USD'
                ? usdKrwRate
                : 1.0;

            return HoldingItem(
              id: -cashAccountId,
              clientId: row.clientId,
              assetId: row.assetId,
              assetTitle: assetRow.alias.isEmpty
                  ? assetRow.title
                  : assetRow.alias,
              assetType: assetRow.assetType,
              isHidden: row.hidden,
              currencyCode: currencyCode,
              exchangeRate: currencyCode == 'USD' ? usdKrwRate : 1.0,
              marketUpdatedAt: null,
              exchangeCode: '',
              name: row.name,
              symbol: '',
              quantity: balance,
              averagePrice: cashPurchaseUnitPrice,
              currentPrice: 1,
              note: row.note,
              transactions: holdingTransactions,
            );
          })
          .toList(growable: false);

      final assetHoldings = [...investmentHoldings, ...cashHoldings];

      final assetTransactions = const <TransactionItem>[];

      final visibleAssetHoldings = assetHoldings
          .where((holding) => !holding.isHidden)
          .toList(growable: false);
      final valuationAmount = visibleAssetHoldings.fold<double>(
        0,
        (sum, holding) => sum + holding.valuationAmount,
      );
      final purchaseAmount = visibleAssetHoldings.fold<double>(
        0,
        (sum, holding) => sum + holding.purchaseAmount,
      );
      final profitRate = purchaseAmount == 0
          ? 0.0
          : ((valuationAmount - purchaseAmount) / purchaseAmount) * 100;

      return AssetItem(
        id: assetRow.id,
        clientId: assetRow.clientId,
        assetType: assetRow.assetType,
        title: assetRow.title,
        alias: assetRow.alias.isEmpty ? assetRow.title : assetRow.alias,
        isHidden: assetRow.hidden,
        closedAt: DateTime.tryParse(assetRow.closedAt ?? ''),
        pendingClosed: assetRow.pendingClosed,
        currencyCode: assetRow.currencyCode,
        value: visibleAssetHoldings.isEmpty
            ? assetRow.value
            : MoneyfyDisplayCurrencySettings.formatAmountFromKrw(
                valuationAmount,
              ),
        change: visibleAssetHoldings.isEmpty
            ? assetRow.change
            : _formatPercent(profitRate),
        icon: AssetGroupIcon.fromCodePoint(assetRow.iconCodePoint).icon,
        quantityLabel: assetRow.quantityLabel,
        quantityValue: visibleAssetHoldings.isEmpty
            ? assetRow.quantityValue
            : '${visibleAssetHoldings.length}개',
        averageLabel: assetRow.averageLabel,
        averageValue: visibleAssetHoldings.isEmpty
            ? assetRow.averageValue
            : _formatPercent(profitRate),
        note: assetRow.note,
        holdings: assetHoldings,
        transactions: assetTransactions,
      );
    }).toList();
  }

  Future<List<AssetItem>> fetchAssetsForTrading() async => (await fetchAssets())
      .where((asset) => asset.pendingClosed != true)
      .toList(growable: false);

  Future<AssetItem?> fetchAssetById(
    int assetId, {
    bool includeClosed = false,
  }) async {
    final items = await fetchAssets(includeClosed: includeClosed);
    for (final item in items) {
      if (item.id == assetId) return item;
    }
    return null;
  }

  Future<AssetItem?> fetchAssetByClientId(
    String clientId, {
    bool includeClosed = false,
  }) async {
    final normalized = clientId.trim();
    if (normalized.isEmpty) return null;
    final items = await fetchAssets(includeClosed: includeClosed);
    for (final item in items) {
      if ((item.clientId ?? '').trim() == normalized) return item;
    }
    return null;
  }

  Future<void> _refreshAssetSummary(
    int assetId, {
    bool markDirty = true,
  }) async {
    final asset = await fetchAssetById(assetId);
    if (asset == null) return;

    await (update(assets)..where((table) => table.id.equals(assetId))).write(
      AssetsCompanion(
        dirty: markDirty ? const Value(true) : const Value.absent(),
        lastModifiedAt: markDirty
            ? Value(_syncTimestamp())
            : const Value.absent(),
        value: Value(asset.value),
        change: Value(asset.change),
        quantityValue: Value(asset.quantityValue),
        averageValue: Value(asset.averageValue),
      ),
    );
  }

  Future<List<Map<String, Object?>>> fetchCashAccountDebugRows(
    int assetId,
  ) async {
    final rows =
        await (select(cashAccounts)
              ..where(
                (table) =>
                    table.assetId.equals(assetId) & table.deletedAt.isNull(),
              )
              ..orderBy([
                (table) => OrderingTerm.asc(table.sortOrder),
                (table) => OrderingTerm.asc(table.id),
              ]))
            .get();

    return rows
        .map(
          (row) => <String, Object?>{
            'id': row.id,
            'asset_id': row.assetId,
            'hidden': row.hidden ? 1 : 0,
            'currency_code': row.currencyCode,
            'name': row.name,
            'base_balance': row.baseBalance,
            'balance': row.balance,
            'note': row.note,
            'sort_order': row.sortOrder,
          },
        )
        .toList(growable: false);
  }

  Future<HoldingItem?> fetchHoldingById(int holdingId) async {
    if (holdingId > 0) {
      final query = select(holdings).join([
        innerJoin(assets, assets.id.equalsExp(holdings.assetId)),
      ])..where(holdings.id.equals(holdingId) & holdings.deletedAt.isNull() &
          assets.deletedAt.isNull() & assets.closedAt.isNull());
      final row = await query.getSingleOrNull();
      if (row == null) return null;
      final holding = row.readTable(holdings);
      final transactions = await _fetchLedgerInvestmentTransactionsByHoldingId(holdingId: holdingId);
      return _investmentHoldingItem(
        holding,
        row.readTable(assets),
        usdKrwRate: holding.currencyCode == 'USD' ? await fetchLatestExchangeRate() ?? 1 : 1,
        transactions: transactions[holdingId] ?? const [],
      );
    }
    final items = await fetchAssets();
    for (final asset in items) {
      for (final holding in asset.holdings) {
        if (holding.id == holdingId) return holding;
      }
    }
    return null;
  }

  Future<HoldingItem?> fetchHoldingByClientId(String clientId) async {
    final normalized = clientId.trim();
    if (normalized.isEmpty) return null;
    final items = await fetchAssets();
    for (final asset in items) {
      for (final holding in asset.holdings) {
        if ((holding.clientId ?? '').trim() == normalized) return holding;
      }
    }
    return null;
  }

  Future<int?> resolveCashHoldingId({
    required int holdingId,
    String? clientId,
  }) async {
    final cashAccountId = holdingId.abs();
    final cashAccount =
        await (select(cashAccounts)..where(
              (table) =>
                  table.id.equals(cashAccountId) & table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (cashAccount != null) return -cashAccount.id;

    final normalizedClientId = clientId?.trim() ?? '';
    if (normalizedClientId.isEmpty) return null;

    final holdingByClientId = await fetchHoldingByClientId(normalizedClientId);
    final resolvedId = holdingByClientId?.id;
    if (resolvedId != null && resolvedId < 0) return resolvedId;
    return null;
  }

  Future<int> createAsset({
    required String assetType,
    required String title,
    required String alias,
    required bool hidden,
    required String currencyCode,
    required String value,
    required String change,
    required IconData icon,
    required String quantityLabel,
    required String quantityValue,
    required String averageLabel,
    required String averageValue,
    required String note,
    Set<String> defaultCashCurrencies = const {},
  }) async {
    final insertedId = await transaction(() async {
      final maxQuery = selectOnly(assets)..addColumns([assets.sortOrder.max()]);
      final currentMax =
          (await maxQuery.getSingleOrNull())?.read(assets.sortOrder.max()) ??
          -1;

      final assetId = await into(assets).insert(
        AssetsCompanion.insert(
          clientId: Value(_uuid.v4()),
          dirty: const Value(true),
          lastModifiedAt: Value(_syncTimestamp()),
          assetType: Value(assetType),
          title: title,
          alias: Value(alias),
          hidden: Value(hidden),
          currencyCode: Value(currencyCode),
          value: value,
          change: change,
          iconCodePoint: AssetGroupIcon.codePointForStorage(icon),
          quantityLabel: quantityLabel,
          quantityValue: quantityValue,
          averageLabel: averageLabel,
          averageValue: averageValue,
          note: note,
          sortOrder: currentMax + 1,
        ),
      );
      for (final currency in defaultCashCurrencies) {
        await _ensureSettlementCashAccount(
          assetId: assetId,
          currencyCode: currency,
        );
      }
      return assetId;
    });
    await refreshTodaySnapshot();
    return insertedId;
  }

  Future<void> updateAssetItem(AssetItem item, {bool updateIcon = true}) =>
      transaction(() async {
        if (item.id == null) return;
        await _requireActiveAssets([item.id]);

        await (update(
          assets,
        )..where((table) => table.id.equals(item.id!))).write(
          AssetsCompanion(
            dirty: const Value(true),
            lastModifiedAt: Value(_syncTimestamp()),
            assetType: Value(item.assetType),
            title: Value(item.title),
            alias: Value(item.alias),
            hidden: Value(item.isHidden),
            currencyCode: Value(item.currencyCode),
            value: Value(item.value),
            change: Value(item.change),
            iconCodePoint: updateIcon
                ? Value(AssetGroupIcon.codePointForStorage(item.icon))
                : const Value.absent(),
            quantityLabel: Value(item.quantityLabel),
            quantityValue: Value(item.quantityValue),
            averageLabel: Value(item.averageLabel),
            averageValue: Value(item.averageValue),
            note: Value(item.note),
          ),
        );
        await refreshTodaySnapshot();
      });

  Future<void> reorderAssets(List<int> assetIds) async {
    await transaction(() async {
      for (var index = 0; index < assetIds.length; index++) {
        await (update(
          assets,
        )..where((table) => table.id.equals(assetIds[index]))).write(
          AssetsCompanion(
            sortOrder: Value(index),
            dirty: const Value(true),
            lastModifiedAt: Value(_syncTimestamp()),
          ),
        );
      }
    });
    await refreshTodaySnapshot();
  }

  Future<void> deleteAssetItem(int assetId) async {
    await transaction(() async {
      if (!await canDeleteEmptyAsset(assetId)) {
        throw StateError('종목, 계좌 또는 기록이 있는 자산군은 사용 종료해 주세요.');
      }
      await _softDeleteByIds('assets', [assetId]);
    });
  }

  Future<void> updateAssetHidden(int assetId, bool isHidden) =>
      transaction(() async {
        await _requireActiveAssets([assetId]);
        await (update(assets)..where((table) => table.id.equals(assetId)))
            .write(AssetsCompanion(hidden: Value(isHidden)));
        await refreshTodaySnapshot();
      });

  Future<int> createHolding({
    required int assetId,
    required String currencyCode,
    required String exchangeCode,
    required String name,
    required String symbol,
    required double quantity,
    required double averagePrice,
    required double currentPrice,
    required String note,
  }) => transaction(() async {
    await _requireActiveAssets([assetId]);
    final assetRow = await (select(
      assets,
    )..where((table) => table.id.equals(assetId))).getSingleOrNull();
    if (assetRow?.assetType == '현금') {
      final balance =
          (quantity != 0
                  ? quantity
                  : (currentPrice != 0
                        ? currentPrice
                        : (averagePrice != 0 ? averagePrice : 0.0)))
              .toDouble();
      return createCashAccount(
        assetId: assetId,
        currencyCode: currencyCode,
        name: name,
        note: note,
        balance: balance,
      );
    }

    final maxQuery = selectOnly(holdings)
      ..addColumns([holdings.sortOrder.max()])
      ..where(holdings.assetId.equals(assetId) & holdings.deletedAt.isNull());
    final currentMax =
        (await maxQuery.getSingleOrNull())?.read(holdings.sortOrder.max()) ??
        -1;

    final averagePriceSource = _initialAveragePriceSource(
      currencyCode: currencyCode,
      averagePrice: averagePrice,
    );
    final insertedId = await into(holdings).insert(
      HoldingsCompanion.insert(
        assetId: assetId,
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(_syncTimestamp()),
        currencyCode: Value(currencyCode),
        marketUpdatedAt: const Value.absent(),
        exchangeCode: Value(exchangeCode),
        name: name,
        symbol: symbol,
        quantity: quantity,
        averagePrice: averagePrice,
        averagePriceSource: Value(averagePriceSource),
        averagePriceKrw: Value(averagePrice),
        averagePurchaseFxRate: Value(
          _initialAveragePurchaseFxRate(
            currencyCode: currencyCode,
            averagePriceSource: averagePriceSource,
            averagePriceKrw: averagePrice,
          ),
        ),
        costBasisKrw: Value(quantity * averagePrice),
        currentPrice: currentPrice,
        note: note,
        sortOrder: currentMax + 1,
      ),
    );
    await refreshTodaySnapshot();
    return insertedId;
  });

  Future<int> createHoldingWithInitialBuy({
    required int assetId,
    required String currencyCode,
    required String exchangeCode,
    required String holdingName,
    required String symbol,
    required double currentPrice,
    required String note,
    required String date,
    required String transactionName,
    required String amount,
    required String quantity,
    bool includeInCalculations = true,
    double? tradeFxRate,
  }) {
    return transaction(() async {
      final initialPrice = currentPrice.isFinite && currentPrice > 0
          ? currentPrice
          : _parseTransactionNumber(amount);
      if (!initialPrice.isFinite || initialPrice <= 0) {
        throw ArgumentError.value(amount, 'amount', '매수 단가는 0보다 커야 합니다.');
      }
      final holdingId = await createHolding(
        assetId: assetId,
        currencyCode: currencyCode,
        exchangeCode: exchangeCode,
        name: holdingName,
        symbol: symbol,
        quantity: 0,
        averagePrice: 0,
        currentPrice: initialPrice,
        note: note,
      );
      await createTransaction(
        assetId: assetId,
        holdingId: holdingId,
        date: date,
        type: '매수',
        name: transactionName,
        amount: amount,
        quantity: quantity,
        includeInCalculations: includeInCalculations,
        tradeFxRate: tradeFxRate,
      );
      return holdingId;
    });
  }

  Future<int> createCashAccount({
    required int assetId,
    required String currencyCode,
    required String name,
    required String note,
    double balance = 0,
  }) => transaction(() async {
    await _requireActiveAssets([assetId]);
    final maxQuery = selectOnly(cashAccounts)
      ..addColumns([cashAccounts.sortOrder.max()])
      ..where(
        cashAccounts.assetId.equals(assetId) & cashAccounts.deletedAt.isNull(),
      );
    final currentMax =
        (await maxQuery.getSingleOrNull())?.read(
          cashAccounts.sortOrder.max(),
        ) ??
        -1;

    final inserted = await into(cashAccounts).insert(
      CashAccountsCompanion.insert(
        assetId: assetId,
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(_syncTimestamp()),
        currencyCode: Value(currencyCode),
        name: name,
        baseBalance: Value(balance),
        balance: Value(balance),
        note: Value(note),
        hidden: const Value(false),
        sortOrder: Value(currentMax + 1),
      ),
    );
    await refreshTodaySnapshot();
    return -inserted;
  });

  Future<int> _insertCashAccount({
    required int assetId,
    required String currencyCode,
    required String name,
    required String note,
    required double balance,
  }) => transaction(() async {
    await _requireActiveAssets([assetId]);
    final maxQuery = selectOnly(cashAccounts)
      ..addColumns([cashAccounts.sortOrder.max()])
      ..where(
        cashAccounts.assetId.equals(assetId) & cashAccounts.deletedAt.isNull(),
      );
    final currentMax =
        (await maxQuery.getSingleOrNull())?.read(
          cashAccounts.sortOrder.max(),
        ) ??
        -1;

    return into(cashAccounts).insert(
      CashAccountsCompanion.insert(
        assetId: assetId,
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(_syncTimestamp()),
        currencyCode: Value(currencyCode),
        name: name,
        baseBalance: Value(balance),
        balance: Value(balance),
        note: Value(note),
        hidden: const Value(false),
        sortOrder: Value(currentMax + 1),
      ),
    );
  });

  Future<int> _ensureSettlementCashAccount({
    required int assetId,
    required String currencyCode,
  }) async {
    await _requireActiveAssets([assetId]);
    final existing =
        await (select(cashAccounts)
              ..where(
                (table) =>
                    table.assetId.equals(assetId) &
                    table.currencyCode.equals(currencyCode) &
                    table.deletedAt.isNull(),
              )
              ..orderBy([
                (table) => OrderingTerm.asc(table.sortOrder),
                (table) => OrderingTerm.asc(table.id),
              ])
              ..limit(1))
            .getSingleOrNull();
    if (existing != null) return existing.id;

    return _insertCashAccount(
      assetId: assetId,
      currencyCode: currencyCode,
      name: '$currencyCode 현금 계좌',
      note: '',
      balance: 0,
    );
  }

  Future<double> _cashAccountBalanceExcluding({
    required int cashAccountId,
    Set<int> excludedTransactionIds = const {},
  }) async {
    final account = await (select(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).getSingleOrNull();
    if (account == null) {
      throw StateError('현금 계좌를 찾을 수 없습니다.');
    }
    if (excludedTransactionIds.isEmpty) {
      return account.balance;
    }

    final rows =
        await (select(cashTransactions)..where(
              (table) =>
                  table.cashAccountId.equals(cashAccountId) &
                  table.deletedAt.isNull(),
            ))
            .get();

    return rows.fold<double>(account.baseBalance, (balance, row) {
      if (excludedTransactionIds.contains(row.id)) return balance;
      return balance +
          _cashTransactionBalanceDelta(type: row.type, amount: row.amount);
    });
  }

  Future<void> _ensureSufficientCashBalance({
    required int cashAccountId,
    required String type,
    required String amount,
    Set<int> excludedTransactionIds = const {},
  }) async {
    final requiredAmount = _cashOutgoingAmount(type: type, amount: amount);
    if (requiredAmount <= 0) return;

    final availableBalance = await _cashAccountBalanceExcluding(
      cashAccountId: cashAccountId,
      excludedTransactionIds: excludedTransactionIds,
    );
    if (availableBalance + 0.0000001 < requiredAmount) {
      throw StateError(
        '현금 잔액이 부족합니다. 필요 ${_formatPlainNumber(requiredAmount)} / 보유 ${_formatPlainNumber(availableBalance)}',
      );
    }
  }

  Future<void> _ensureSufficientHoldingQuantityForSell({
    required int holdingId,
    required String type,
    required String quantity,
    int? editingAssetTransactionId,
  }) async {
    final normalizedType = _normalizeTransactionType(type);
    if (normalizedType != '매도') return;

    final sellQuantity = _parseTransactionNumber(quantity).abs();
    if (sellQuantity <= 0) {
      throw StateError('매도 수량이 0보다 커야 합니다.');
    }

    final holdingRow = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holdingRow == null) {
      throw StateError('보유 종목 정보를 찾을 수 없습니다.');
    }

    var availableQuantity = holdingRow.quantity;

    // When editing, holding.quantity already includes the old transaction.
    // Restore that old effect before validating the replacement sell.
    if (editingAssetTransactionId != null) {
      final existing =
          await (select(transactions)..where(
                (table) =>
                    table.id.equals(editingAssetTransactionId) &
                    table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (existing != null) {
        final existingQuantity = _parseTransactionNumber(
          existing.quantity,
        ).abs();
        switch (_normalizeTransactionType(existing.type)) {
          case '초기':
          case '매수':
          case '입금':
            availableQuantity -= existingQuantity;
            break;
          case '매도':
          case '출금':
            availableQuantity += existingQuantity;
            break;
        }
      }
    }

    if (isEffectivelyZeroQuantity(availableQuantity)) {
      availableQuantity = 0;
    }

    if (exceedsAvailableQuantity(
      requested: sellQuantity,
      available: availableQuantity,
    )) {
      throw InsufficientSellQuantityError(
        requested: sellQuantity,
        available: availableQuantity,
      );
    }
  }

  Future<void> _ensureSufficientSettlementCashForBuy({
    required int assetId,
    required int holdingId,
    required String type,
    required String amount,
    required String quantity,
    int? editingAssetTransactionId,
  }) async {
    final normalizedType = _normalizeTransactionType(type);
    if (normalizedType != '매수') return;

    final holdingRow = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holdingRow == null) {
      throw StateError('보유 종목 정보를 찾을 수 없습니다.');
    }

    final cashAccountId = await _ensureSettlementCashAccount(
      assetId: assetId,
      currencyCode: holdingRow.currencyCode,
    );
    final cashAccountRow = await (select(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).getSingleOrNull();
    if (cashAccountRow == null) {
      throw StateError('결제 현금 계좌를 찾을 수 없습니다.');
    }

    var availableBalance = cashAccountRow.balance;

    // Editing an existing trade: restore the previous linked cash effect
    // before checking affordability of the new buy amount.
    if (editingAssetTransactionId != null) {
      final linkedTransactionKey = -editingAssetTransactionId;
      final linked =
          await (select(cashTransactions)
                ..where(
                  (table) =>
                      (table.linkedTransactionId.equals(linkedTransactionKey) |
                          table.linkedTransactionId.equals(
                            editingAssetTransactionId,
                          )) &
                      table.deletedAt.isNull() &
                      table.type.isIn(const ['매수', '매도', '입금', '출금']),
                )
                ..limit(1))
              .getSingleOrNull();
      if (linked != null) {
        final linkedAmount = _parseTransactionNumber(linked.amount).abs();
        switch (_normalizeTransactionType(linked.type)) {
          case '출금':
          case '매수':
            availableBalance += linkedAmount;
            break;
          case '입금':
          case '매도':
            availableBalance -= linkedAmount;
            break;
        }
      }
    }

    final requiredAmount = _tradeSettlementAmount(
      amount: amount,
      quantity: quantity,
    );
    if (requiredAmount <= 0) {
      throw StateError('매수 총액이 0보다 커야 합니다.');
    }
    if (availableBalance + 0.0000001 < requiredAmount) {
      throw StateError(
        '매수 가능 현금이 부족합니다. 필요 ${_formatPlainNumber(requiredAmount)} / 보유 ${_formatPlainNumber(availableBalance)}',
      );
    }
  }

  Future<int> _nextCashTransactionSortOrder(int cashAccountId) async {
    final maxQuery = selectOnly(cashTransactions)
      ..addColumns([cashTransactions.sortOrder.max()])
      ..where(
        cashTransactions.cashAccountId.equals(cashAccountId) &
            cashTransactions.deletedAt.isNull(),
      );
    return ((await maxQuery.getSingleOrNull())?.read(
              cashTransactions.sortOrder.max(),
            ) ??
            -1) +
        1;
  }

  Future<int?> _upsertLinkedCashTransactionForHoldingTrade({
    required int assetTransactionId,
    required int assetId,
    required int holdingId,
    required String date,
    required String type,
    required String name,
    required String amount,
    required String quantity,
  }) async {
    final normalizedType = _normalizeTransactionType(type);
    if (!_shouldSyncHoldingTransactionWithCash(normalizedType)) return null;

    final holdingRow = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holdingRow == null) return null;

    final cashAccountId = await _ensureSettlementCashAccount(
      assetId: assetId,
      currencyCode: holdingRow.currencyCode,
    );
    final linkedTransactionKey = -assetTransactionId;
    final normalizedAmount = _formatPlainNumber(
      _tradeSettlementAmount(amount: amount, quantity: quantity),
    );
    final cashTransactionType = normalizedType == '매수' ? '출금' : '입금';
    final existing =
        await (select(cashTransactions)
              ..where(
                (table) =>
                    (table.linkedTransactionId.equals(linkedTransactionKey) |
                        table.linkedTransactionId.equals(assetTransactionId)) &
                    table.type.isIn(const ['매수', '매도', '입금', '출금']),
              )
              ..limit(1))
            .getSingleOrNull();

    if (existing == null) {
      final insertedId = await into(cashTransactions).insert(
        CashTransactionsCompanion.insert(
          assetId: assetId,
          cashAccountId: cashAccountId,
          clientId: Value(_uuid.v4()),
          dirty: const Value(true),
          lastModifiedAt: Value(_syncTimestamp()),
          linkedTransactionId: Value(linkedTransactionKey),
          date: date,
          type: cashTransactionType,
          name: name,
          amount: normalizedAmount,
          sortOrder: Value(await _nextCashTransactionSortOrder(cashAccountId)),
        ),
      );
      await _recalculateCashAccountFromTransactions(cashAccountId);
      return insertedId;
    }

    final previousCashAccountId = existing.cashAccountId;
    var nextSortOrder = existing.sortOrder;
    if (previousCashAccountId != cashAccountId) {
      nextSortOrder = await _nextCashTransactionSortOrder(cashAccountId);
    }

    await (update(
      cashTransactions,
    )..where((table) => table.id.equals(existing.id))).write(
      CashTransactionsCompanion(
        dirty: const Value(true),
        lastModifiedAt: Value(_syncTimestamp()),
        assetId: Value(assetId),
        cashAccountId: Value(cashAccountId),
        linkedTransactionId: Value(linkedTransactionKey),
        date: Value(date),
        type: Value(cashTransactionType),
        name: Value(name),
        amount: Value(normalizedAmount),
        sortOrder: Value(nextSortOrder),
      ),
    );
    if (previousCashAccountId != cashAccountId) {
      await _recalculateCashAccountFromTransactions(previousCashAccountId);
    }
    await _recalculateCashAccountFromTransactions(cashAccountId);
    return existing.id;
  }

  Future<void> _ensureHoldingOpeningLedgerLine(int holdingId) async {
    final holdingRow = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holdingRow == null || holdingRow.quantity <= 0) return;

    final existing = await customSelect(
      '''
        SELECT COUNT(*) AS count
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('history_display', 'record_only')
          AND tl.holding_id = ?
          AND ABS(tl.quantity_delta) > ?
      ''',
      variables: [
        Variable.withInt(holdingId),
        Variable.withReal(moneyfyQuantityTolerance),
      ],
      readsFrom: {transactionEvents, transactionLines},
    ).getSingle();
    if (existing.read<int>('count') > 0) return;

    final averagePriceKrw = _holdingAveragePriceKrw(holdingRow);
    final costBasisKrw = _holdingCostBasisKrw(holdingRow);
    final sourceCostBasis = _holdingSourceCostBasis(holdingRow);
    final sourceUnitPrice = holdingRow.quantity == 0
        ? 0.0
        : sourceCostBasis / holdingRow.quantity;
    final timestamp = _syncTimestamp();
    final eventId = await into(transactionEvents).insert(
      TransactionEventsCompanion.insert(
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        occurredAt: '1900-01-01',
        kind: 'opening_balance',
        title: Value(holdingRow.name),
        source: const Value('ledger'),
        flowCategory: const Value(TransactionFlowCategory.internal),
        sortOrder: const Value(0),
      ),
    );
    await into(transactionLines).insert(
      TransactionLinesCompanion.insert(
        eventId: eventId,
        assetId: Value(holdingRow.assetId),
        holdingId: Value(holdingId),
        clientId: Value(_uuid.v4()),
        dirty: const Value(true),
        lastModifiedAt: Value(timestamp),
        action: 'opening_quantity',
        currencyCode: Value(holdingRow.currencyCode),
        quantityDelta: Value(holdingRow.quantity),
        unitPrice: Value(
          holdingRow.currencyCode == 'USD' && sourceUnitPrice > 0
              ? sourceUnitPrice
              : averagePriceKrw,
        ),
        grossAmount: Value(
          holdingRow.currencyCode == 'USD' && sourceCostBasis > 0
              ? sourceCostBasis
              : costBasisKrw,
        ),
        costBasisDelta: Value(costBasisKrw),
        costBasisSourceDelta: Value(
          holdingRow.currencyCode == 'USD' ? sourceCostBasis : costBasisKrw,
        ),
      ),
    );
  }

  Future<void> _deleteLinkedCashTransactionForHoldingTrade(
    int assetTransactionId,
  ) async {
    final linkedTransactionKey = -assetTransactionId;
    final linked =
        await (select(cashTransactions)
              ..where(
                (table) =>
                    (table.linkedTransactionId.equals(linkedTransactionKey) |
                        table.linkedTransactionId.equals(assetTransactionId)) &
                    table.deletedAt.isNull() &
                    table.type.isIn(const ['매수', '매도', '입금', '출금']),
              )
              ..limit(1))
            .getSingleOrNull();
    if (linked == null) return;

    await _softDeleteByIds('cash_transactions', [linked.id]);
    await _recalculateCashAccountFromTransactions(linked.cashAccountId);
  }

  Future<void> moveHolding({
    required int holdingId,
    required int sourceAssetId,
    required int destinationAssetId,
    double? quantity,
    HoldingItem? expectedSource,
    HoldingItem? expectedMergeTarget,
  }) async {
    await transaction(() async {
      await _requireActiveAssets([sourceAssetId, destinationAssetId]);
      final holding =
          await (select(holdings)..where(
                (row) => row.id.equals(holdingId) & row.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (holding == null || holding.quantity <= 0) {
        if (expectedSource != null) throw HoldingMoveChangedError();
        throw StateError('이동할 보유 종목을 찾을 수 없습니다.');
      }
      if (holding.assetId != sourceAssetId) {
        throw HoldingMoveChangedError();
      }
      bool matchesPreview(Holding row, HoldingItem preview) {
        return row.id == preview.id &&
            row.clientId == preview.clientId &&
            row.symbol == preview.symbol &&
            row.exchangeCode == preview.exchangeCode &&
            row.currencyCode == preview.currencyCode &&
            isEffectivelyZeroQuantity(row.quantity - preview.quantity) &&
            (row.averagePrice - preview.averagePrice).abs() <= 0.0001 &&
            (row.averagePriceSource - (preview.averagePriceSource ?? 0))
                    .abs() <=
                0.0001;
      }

      if (expectedSource != null && !matchesPreview(holding, expectedSource)) {
        throw HoldingMoveChangedError();
      }
      final requestedQuantity = quantity ?? holding.quantity;
      if (!requestedQuantity.isFinite ||
          requestedQuantity <= moneyfyQuantityTolerance ||
          exceedsAvailableQuantity(
            requested: requestedQuantity,
            available: holding.quantity,
          )) {
        throw StateError('이동 수량은 0보다 크고 보유 수량 이하여야 합니다.');
      }
      final isPartial = !isEffectivelyZeroQuantity(
        holding.quantity - requestedQuantity,
      );
      final moveQuantity = isPartial ? requestedQuantity : holding.quantity;
      final groups =
          await (select(assets)..where(
                (row) =>
                    row.id.isIn([sourceAssetId, destinationAssetId]) &
                    row.deletedAt.isNull(),
              ))
              .get();
      final source = groups.where((row) => row.id == sourceAssetId).firstOrNull;
      final destination = groups
          .where((row) => row.id == destinationAssetId)
          .firstOrNull;
      if (source == null ||
          destination == null ||
          source.id == destination.id ||
          source.assetType == '현금' ||
          destination.assetType == '현금' ||
          destination.hidden) {
        throw StateError('이동할 수 있는 자산군을 선택해 주세요.');
      }

      final destinationHoldings =
          await (select(holdings)..where(
                (row) =>
                    row.assetId.equals(destinationAssetId) &
                    row.deletedAt.isNull(),
              ))
              .get();
      final sourceItem = _investmentHoldingItem(holding, source);
      final instrumentAssetType =
          holding.instrumentAssetType ??
          (source.assetType == destination.assetType ? null : source.assetType);
      final mergeTargets = destinationHoldings
          .where(
            (row) => sourceItem.matchesMergeInstrument(
              _investmentHoldingItem(row, destination),
            ),
          )
          .toList();
      if (mergeTargets.length > 1) {
        throw StateError('같은 종목이 여러 건 있어 합칠 보유분을 확인할 수 없습니다.');
      }
      final mergeTarget = mergeTargets.singleOrNull;
      if (expectedMergeTarget != null &&
          (mergeTarget == null ||
              !matchesPreview(mergeTarget, expectedMergeTarget))) {
        throw HoldingMoveChangedError();
      }
      if (mergeTarget != null && expectedMergeTarget == null) {
        throw HoldingMoveChangedError();
      }
      final symbol = holding.symbol.trim().toUpperCase();
      final duplicate = destinationHoldings.any((row) {
        final otherSymbol = row.symbol.trim().toUpperCase();
        if (symbol.isEmpty || otherSymbol.isEmpty) {
          return row.name.trim().toLowerCase() ==
                  holding.name.trim().toLowerCase() &&
              row.currencyCode == holding.currencyCode;
        }
        return otherSymbol == symbol &&
            row.currencyCode == holding.currencyCode;
      });
      if (mergeTarget == null && duplicate) {
        throw StateError('같은 종목의 시장과 거래 통화를 확인해 주세요.');
      }

      final now = DateTime.now();
      final timestamp = now.toIso8601String();
      final lastOrder = destinationHoldings.fold<int>(
        -1,
        (last, row) => row.sortOrder > last ? row.sortOrder : last,
      );
      var destinationHoldingId = holdingId;
      var movedCostKrw = 0.0;
      var movedSourceCost = 0.0;
      final movesBasis = isPartial || mergeTarget != null;
      if (movesBasis) {
        await _ensureHoldingOpeningLedgerLine(holdingId);
        final ratio = moveQuantity / holding.quantity;
        movedCostKrw = _holdingCostBasisKrw(holding) * ratio;
        movedSourceCost = _holdingSourceCostBasis(holding) * ratio;
        if (mergeTarget != null) {
          await _ensureHoldingOpeningLedgerLine(mergeTarget.id);
          destinationHoldingId = mergeTarget.id;
        } else {
          destinationHoldingId = await into(holdings).insert(
            holding
                .toCompanion(false)
                .copyWith(
                  id: const Value.absent(),
                  assetId: Value(destinationAssetId),
                  instrumentAssetType: Value(instrumentAssetType),
                  clientId: Value(_uuid.v4()),
                  dirty: const Value(true),
                  lastModifiedAt: Value(timestamp),
                  sortOrder: Value(lastOrder + 1),
                ),
          );
        }
      }
      String name(Asset asset) =>
          asset.alias.isEmpty ? asset.title : asset.alias;
      // Older lines can infer the asset from the current holding. Pin them
      // before changing that association.
      if (!movesBasis) {
        await (update(transactionLines)..where(
              (row) =>
                  row.holdingId.equals(holdingId) &
                  row.assetId.isNull() &
                  row.deletedAt.isNull(),
            ))
            .write(
              TransactionLinesCompanion(
                assetId: Value(sourceAssetId),
                dirty: const Value(true),
                lastModifiedAt: Value(timestamp),
              ),
            );
      }
      final eventId = await into(transactionEvents).insert(
        TransactionEventsCompanion.insert(
          clientId: Value(_uuid.v4()),
          dirty: const Value(true),
          lastModifiedAt: Value(timestamp),
          occurredAt: _normalizeStoredDateKey(timestamp),
          kind: mergeTarget != null
              ? 'holding_merge'
              : isPartial
              ? 'holding_split'
              : 'holding_move',
          title: Value(holding.name),
          memo: Value('${name(source)} → ${name(destination)}'),
          source: Value(movesBasis ? 'ledger' : 'history_display'),
        ),
      );
      await batch(
        (batch) => batch.insertAll(transactionLines, [
          for (final (assetId, lineHoldingId, action, order, direction) in [
            (
              sourceAssetId,
              holdingId,
              mergeTarget != null
                  ? 'holding_merge_out'
                  : isPartial
                  ? 'holding_split_out'
                  : 'holding_move_out',
              0,
              -1,
            ),
            (
              destinationAssetId,
              destinationHoldingId,
              mergeTarget != null
                  ? 'holding_merge_in'
                  : isPartial
                  ? 'holding_split_in'
                  : 'holding_move_in',
              1,
              1,
            ),
          ])
            TransactionLinesCompanion.insert(
              eventId: eventId,
              assetId: Value(assetId),
              holdingId: Value(lineHoldingId),
              clientId: Value(_uuid.v4()),
              dirty: const Value(true),
              lastModifiedAt: Value(timestamp),
              action: action,
              currencyCode: Value(holding.currencyCode),
              quantityDelta: Value(movesBasis ? direction * moveQuantity : 0),
              costBasisDelta: Value(direction * movedCostKrw),
              costBasisSourceDelta: Value(direction * movedSourceCost),
              sortOrder: Value(order),
            ),
        ]),
      );
      if (movesBasis) {
        for (final (id, expectedUnits, expectedCost, expectedSourceCost) in [
          (
            holdingId,
            holding.quantity - moveQuantity,
            _holdingCostBasisKrw(holding) - movedCostKrw,
            _holdingSourceCostBasis(holding) - movedSourceCost,
          ),
          (
            destinationHoldingId,
            (mergeTarget?.quantity ?? 0) + moveQuantity,
            (mergeTarget == null ? 0 : _holdingCostBasisKrw(mergeTarget)) +
                movedCostKrw,
            (mergeTarget == null ? 0 : _holdingSourceCostBasis(mergeTarget)) +
                movedSourceCost,
          ),
        ]) {
          await _recalculateHoldingFromLedgerLines(
            id,
            refreshAssetSummary: false,
          );
          final updated = await (select(
            holdings,
          )..where((row) => row.id.equals(id))).getSingle();
          if (!isEffectivelyZeroQuantity(updated.quantity - expectedUnits) ||
              (updated.costBasisKrw - expectedCost).abs() > 0.0001 ||
              (updated.averagePriceSource * updated.quantity -
                          expectedSourceCost)
                      .abs() >
                  0.0001) {
            throw StateError('보유 수량 또는 원가가 거래 내역과 일치하지 않습니다.');
          }
        }
        return;
      }
      await (update(holdings)..where((row) => row.id.equals(holdingId))).write(
        HoldingsCompanion(
          assetId: Value(destinationAssetId),
          instrumentAssetType: Value(instrumentAssetType),
          sortOrder: Value(lastOrder + 1),
          dirty: const Value(true),
          lastModifiedAt: Value(timestamp),
        ),
      );
      final updatedSource = await fetchAssetById(sourceAssetId);
      if (updatedSource != null &&
          updatedSource.holdings.every((row) => row.isHidden)) {
        await (update(
          assets,
        )..where((row) => row.id.equals(sourceAssetId))).write(
          AssetsCompanion(
            value: const Value('0'),
            change: const Value(''),
            quantityValue: const Value('0개'),
            averageValue: const Value(''),
          ),
        );
      }
    });
  }

  Future<void> updateHoldingItem(HoldingItem item) => transaction(() async {
    if (item.id != null) await _requireActiveHolding(item.id!);
    if (item.id == null) return;

    if (item.id! < 0 || item.assetType == '현금') {
      final cashAccountId = item.id!.abs();
      final ledgerRow = await customSelect(
        '''
          SELECT COALESCE(SUM(tl.cash_delta), 0) AS cash_delta
          FROM transaction_lines tl
          INNER JOIN transaction_events te ON te.id = tl.event_id
          WHERE tl.deleted_at IS NULL
            AND te.deleted_at IS NULL
            AND te.source NOT IN ('history_display', 'record_only')
            AND tl.cash_account_id = ?
        ''',
        variables: [Variable.withInt(cashAccountId)],
        readsFrom: {transactionEvents, transactionLines},
      ).getSingle();
      final transactionDelta = ledgerRow.read<double>('cash_delta');
      final baseBalance = item.quantity - transactionDelta;
      await (update(
        cashAccounts,
      )..where((table) => table.id.equals(cashAccountId))).write(
        CashAccountsCompanion(
          dirty: const Value(true),
          lastModifiedAt: Value(_syncTimestamp()),
          currencyCode: Value(item.currencyCode),
          hidden: Value(item.isHidden),
          name: Value(item.name),
          baseBalance: Value(baseBalance),
          balance: Value(item.quantity),
          note: Value(item.note),
        ),
      );
      await refreshTodaySnapshot();
      return;
    }

    await (update(holdings)..where((table) => table.id.equals(item.id!))).write(
      HoldingsCompanion(
        dirty: const Value(true),
        lastModifiedAt: Value(_syncTimestamp()),
        currencyCode: Value(item.currencyCode),
        marketUpdatedAt: Value(item.marketUpdatedAt),
        exchangeCode: Value(item.exchangeCode),
        hidden: Value(item.isHidden),
        name: Value(item.name),
        symbol: Value(item.symbol),
        quantity: Value(item.quantity),
        averagePrice: Value(item.averagePrice),
        averagePriceSource: item.currencyCode == 'USD'
            ? const Value.absent()
            : Value(item.averagePrice),
        averagePriceKrw: Value(item.averagePrice),
        averagePurchaseFxRate: item.currencyCode == 'USD'
            ? const Value.absent()
            : const Value(1),
        costBasisKrw: Value(item.quantity * item.averagePrice),
        currentPrice: Value(item.currentPrice),
        note: Value(item.note),
      ),
    );
    await refreshTodaySnapshot();
  });

  Future<bool> updateHoldingCurrentPrice(
    int holdingId,
    double currentPrice, {
    required String expectedSymbol,
    required String expectedCurrency,
    required String expectedExchange,
    required String? expectedClientId,
    String? recoveredExchange,
  }) async {
    final updated =
        await (update(holdings)..where(
              (t) =>
                  t.id.equals(holdingId) &
                  t.symbol.equals(expectedSymbol) &
                  t.currencyCode.equals(expectedCurrency) &
                  t.exchangeCode.equals(expectedExchange) &
                  (expectedClientId == null
                      ? t.clientId.isNull()
                      : t.clientId.equals(expectedClientId)) &
                  t.deletedAt.isNull(),
            ))
            .write(
              HoldingsCompanion(
                currentPrice: Value(currentPrice),
                marketUpdatedAt: Value(DateTime.now().toIso8601String()),
                exchangeCode: Value.absentIfNull(recoveredExchange),
                dirty: recoveredExchange == null
                    ? const Value.absent()
                    : const Value(true),
                lastModifiedAt: recoveredExchange == null
                    ? const Value.absent()
                    : Value(_syncTimestamp()),
              ),
            );
    if (updated > 0) await refreshTodaySnapshot();
    return updated > 0;
  }

  Future<bool> saveMissingHoldingPrice(
    HoldingItem holding,
    double price, {
    required String ownerId,
    required bool Function() canApply,
  }) async {
    final id = holding.id;
    final clientId = holding.clientId;
    if (id == null ||
        id <= 0 ||
        clientId == null ||
        clientId.isEmpty ||
        !price.isFinite ||
        price <= 0) {
      return false;
    }

    return transaction(() async {
      if (await localDataOwner() != ownerId || !canApply()) return false;
      final updated =
          await (update(holdings)..where(
                (row) =>
                    row.id.equals(id) &
                    row.clientId.equals(clientId) &
                    row.symbol.equals(holding.symbol) &
                    row.currencyCode.equals(holding.currencyCode) &
                    row.exchangeCode.equals(holding.exchangeCode) &
                    row.currentPrice.isSmallerOrEqualValue(0) &
                    row.quantity.isBiggerThanValue(0) &
                    row.deletedAt.isNull(),
              ))
              .write(
                HoldingsCompanion(
                  currentPrice: Value(price),
                  dirty: const Value(true),
                  lastModifiedAt: Value(_syncTimestamp()),
                ),
              );
      if (!canApply()) {
        throw StateError('Account changed during price recovery');
      }
      return updated > 0;
    });
  }

  Future<void> updateHoldingHidden(int holdingId, bool isHidden) =>
      transaction(() async {
        await _requireActiveHolding(holdingId);
        if (holdingId < 0) {
          await (update(cashAccounts)
                ..where((table) => table.id.equals(holdingId.abs())))
              .write(CashAccountsCompanion(hidden: Value(isHidden)));
          await refreshTodaySnapshot();
          return;
        }
        await (update(holdings)..where((table) => table.id.equals(holdingId)))
            .write(HoldingsCompanion(hidden: Value(isHidden)));
        await refreshTodaySnapshot();
      });

  Future<void> deleteHoldingItem(int holdingId) => transaction(() async {
    await _requireActiveHolding(holdingId);
    if (holdingId < 0) {
      await transaction(() async {
        final cashTransactionRows =
            await (select(cashTransactions)..where(
                  (table) =>
                      table.cashAccountId.equals(holdingId.abs()) &
                      table.deletedAt.isNull(),
                ))
                .get();
        await _softDeleteByIds(
          'cash_transactions',
          cashTransactionRows.map((row) => row.id).toList(growable: false),
        );
        await _softDeleteByIds('cash_accounts', [holdingId.abs()]);
      });
      await refreshTodaySnapshot();
      return;
    }
    await transaction(() async {
      final transactionRows =
          await (select(transactions)..where(
                (table) =>
                    table.holdingId.equals(holdingId) &
                    table.deletedAt.isNull(),
              ))
              .get();
      await _softDeleteByIds(
        'transactions',
        transactionRows.map((row) => row.id).toList(growable: false),
      );
      await _softDeleteByIds('holdings', [holdingId]);
    });
    await refreshTodaySnapshot();
  });

  Future<void> reorderHoldings({
    required int assetId,
    required List<int> holdingIds,
  }) async {
    final assetRow = await (select(
      assets,
    )..where((table) => table.id.equals(assetId))).getSingleOrNull();
    if (assetRow?.assetType == '현금') {
      await transaction(() async {
        for (var index = 0; index < holdingIds.length; index++) {
          await (update(cashAccounts)..where(
                (table) =>
                    table.assetId.equals(assetId) &
                    table.id.equals(holdingIds[index].abs()),
              ))
              .write(
                CashAccountsCompanion(
                  sortOrder: Value(index),
                  dirty: const Value(true),
                  lastModifiedAt: Value(_syncTimestamp()),
                ),
              );
        }
      });
      await refreshTodaySnapshot();
      return;
    }
    await transaction(() async {
      for (var index = 0; index < holdingIds.length; index++) {
        await (update(holdings)..where(
              (table) =>
                  table.assetId.equals(assetId) &
                  table.id.equals(holdingIds[index]),
            ))
            .write(
              HoldingsCompanion(
                sortOrder: Value(index),
                dirty: const Value(true),
                lastModifiedAt: Value(_syncTimestamp()),
              ),
            );
      }
    });
    await refreshTodaySnapshot();
  }

  Future<void> reorderCashAccounts({
    required int assetId,
    required List<int> cashAccountIds,
  }) async {
    await transaction(() async {
      for (var index = 0; index < cashAccountIds.length; index++) {
        await (update(cashAccounts)..where(
              (table) =>
                  table.assetId.equals(assetId) &
                  table.id.equals(cashAccountIds[index].abs()),
            ))
            .write(
              CashAccountsCompanion(
                sortOrder: Value(index),
                dirty: const Value(true),
                lastModifiedAt: Value(_syncTimestamp()),
              ),
            );
      }
    });
    await refreshTodaySnapshot();
  }

  Future<int?> fetchLinkedCashTransferCounterpartyHoldingId(
    int transactionId,
  ) async {
    final eventId = transactionId.abs();
    final ledgerRows = await customSelect(
      '''
        SELECT cash_account_id
        FROM transaction_lines
        WHERE event_id = ?
          AND deleted_at IS NULL
          AND action IN ('transfer_out', 'transfer_in')
          AND cash_account_id IS NOT NULL
        ORDER BY sort_order ASC, id ASC
      ''',
      variables: [Variable.withInt(eventId)],
      readsFrom: {transactionLines},
    ).get();
    if (ledgerRows.length >= 2) {
      final sourceCashAccountId = ledgerRows.first.read<int>('cash_account_id');
      final other = ledgerRows
          .map((row) => row.read<int>('cash_account_id'))
          .firstWhere(
            (cashAccountId) => cashAccountId != sourceCashAccountId,
            orElse: () => sourceCashAccountId,
          );
      return -other;
    }

    final row = await (select(
      cashTransactions,
    )..where((table) => table.id.equals(transactionId))).getSingleOrNull();
    if (row?.linkedTransactionId == null) return null;

    final linkedRow =
        await (select(cashTransactions)
              ..where((table) => table.id.equals(row!.linkedTransactionId!)))
            .getSingleOrNull();
    if (linkedRow == null) return null;
    return -linkedRow.cashAccountId;
  }

  Future<int?> fetchLinkedCashTransferSourceHoldingId(int transactionId) async {
    final eventId = transactionId.abs();
    final ledgerRow = await customSelect(
      '''
        SELECT cash_account_id
        FROM transaction_lines
        WHERE event_id = ?
          AND deleted_at IS NULL
          AND action = 'transfer_out'
          AND cash_account_id IS NOT NULL
        ORDER BY sort_order ASC, id ASC
        LIMIT 1
      ''',
      variables: [Variable.withInt(eventId)],
      readsFrom: {transactionLines},
    ).getSingleOrNull();
    final ledgerCashAccountId = ledgerRow?.read<int>('cash_account_id');
    if (ledgerCashAccountId != null) return -ledgerCashAccountId;

    final row = await (select(
      cashTransactions,
    )..where((table) => table.id.equals(transactionId))).getSingleOrNull();
    if (row == null) return null;
    return -row.cashAccountId;
  }

  Future<({int sourceHoldingId, double sourceAmount, int? targetHoldingId})?>
  fetchCashExchangeAccounts(int eventId) async {
    final lines =
        await (select(transactionLines)..where(
              (line) =>
                  line.eventId.equals(eventId) &
                  line.deletedAt.isNull() &
                  line.action.isIn(['fx_out', 'fx_in']) &
                  line.cashAccountId.isNotNull(),
            ))
            .get();
    final source = lines.where((line) => line.action == 'fx_out').firstOrNull;
    if (source == null) return null;
    final targetId = lines
        .where((line) => line.action == 'fx_in')
        .firstOrNull
        ?.cashAccountId;
    return (
      sourceHoldingId: -source.cashAccountId!,
      sourceAmount: source.cashDelta.abs(),
      targetHoldingId: targetId == null ? null : -targetId,
    );
  }

  Future<double?> fetchLinkedCashExchangeRate(int transactionId) async {
    final eventId = transactionId.abs();
    final ledgerRows = await customSelect(
      '''
        SELECT action, fx_rate
        FROM transaction_lines
        WHERE event_id = ?
          AND deleted_at IS NULL
          AND action IN ('fx_out', 'fx_in')
        ORDER BY sort_order ASC, id ASC
      ''',
      variables: [Variable.withInt(eventId)],
      readsFrom: {transactionLines},
    ).get();
    double? ledgerRate;
    for (final row in ledgerRows) {
      final value = row.read<double?>('fx_rate');
      if (value != null && value > 0) {
        ledgerRate = value;
        break;
      }
    }
    if (ledgerRate != null) return ledgerRate;

    final maybeRow = await (select(
      cashTransactions,
    )..where((table) => table.id.equals(transactionId))).getSingleOrNull();
    if (maybeRow?.linkedTransactionId == null) return null;
    final row = maybeRow!;

    final linkedRow =
        await (select(cashTransactions)
              ..where((table) => table.id.equals(row.linkedTransactionId!)))
            .getSingleOrNull();
    if (linkedRow == null) return null;

    final sourceAccount = await (select(
      cashAccounts,
    )..where((table) => table.id.equals(row.cashAccountId))).getSingleOrNull();
    if (sourceAccount == null) return null;

    final sourceAmount = _parseTransactionNumber(row.amount).abs();
    final targetAmount = _parseTransactionNumber(linkedRow.amount).abs();
    if (sourceAmount <= 0 || targetAmount <= 0) return null;

    return sourceAccount.currencyCode == 'KRW'
        ? sourceAmount / targetAmount
        : targetAmount / sourceAmount;
  }

  Future<Map<int, double>> fetchLedgerCashDeltas(int eventId) async {
    final rows = await customSelect(
      '''
        SELECT cash_account_id, SUM(cash_delta) AS cash_delta
        FROM transaction_lines
        WHERE event_id = ? AND deleted_at IS NULL AND cash_account_id IS NOT NULL
        GROUP BY cash_account_id
      ''',
      variables: [Variable.withInt(eventId)],
      readsFrom: {transactionLines},
    ).get();
    return {
      for (final row in rows)
        -row.read<int>('cash_account_id'): row.read<double>('cash_delta'),
    };
  }

  Future<int> createCashTransfer({
    required int assetId,
    required int sourceHoldingId,
    required int targetHoldingId,
    required String date,
    required String name,
    required String amount,
  }) async {
    final sourceCashAccountId = sourceHoldingId.abs();
    final targetCashAccountId = targetHoldingId.abs();
    if (sourceCashAccountId == targetCashAccountId) {
      throw StateError('같은 현금 계좌로는 이체할 수 없습니다.');
    }
    final parsedAmount = _parseTransactionNumber(amount).abs();
    if (!parsedAmount.isFinite || parsedAmount <= 0) {
      throw StateError('이체 금액은 0보다 커야 합니다.');
    }
    final formattedNegativeAmount = _formatPlainNumber(-parsedAmount);
    final normalizedDate = _normalizeStoredDateKey(date);

    late final int sourceTransactionId;
    await transaction(() async {
      await _requireActiveAssets([assetId]);
      await _requireActiveHolding(sourceHoldingId);
      await _requireActiveHolding(targetHoldingId);
      final sourceAccount =
          await (select(cashAccounts)..where(
                (table) =>
                    table.id.equals(sourceCashAccountId) &
                    table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (sourceAccount == null) {
        throw StateError('원천 현금 계좌를 찾을 수 없습니다.');
      }
      await _ensureSufficientCashBalance(
        cashAccountId: sourceCashAccountId,
        type: '이체',
        amount: formattedNegativeAmount,
      );
      final targetAccount =
          await (select(cashAccounts)..where(
                (table) =>
                    table.id.equals(targetCashAccountId) &
                    table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (targetAccount == null) {
        throw StateError('이체 대상 현금 계좌를 찾을 수 없습니다.');
      }
      if (sourceAccount.currencyCode != targetAccount.currencyCode) {
        throw StateError('다른 통화 계좌 간에는 이체할 수 없습니다. 환전을 사용해 주세요.');
      }

      final sourceSortQuery = selectOnly(transactionEvents)
        ..addColumns([transactionEvents.sortOrder.max()])
        ..where(transactionEvents.deletedAt.isNull());
      final sourceMax =
          (await sourceSortQuery.getSingleOrNull())?.read(
            transactionEvents.sortOrder.max(),
          ) ??
          -1;
      final targetMax = sourceMax;

      sourceTransactionId = await _createLedgerCashTransferWithLegacyMirror(
        sourceAssetId: assetId,
        sourceCashAccountId: sourceCashAccountId,
        targetCashAccountId: targetCashAccountId,
        date: normalizedDate,
        name: name,
        amount: parsedAmount,
        sourceSortOrder: sourceMax + 1,
        targetSortOrder: targetMax + 1,
      );
      await _normalizeLedgerTransactionNames(sourceTransactionId);
    });
    await refreshTodaySnapshot();
    return -sourceTransactionId;
  }

  Future<int> createCashExchange({
    required int assetId,
    required int sourceHoldingId,
    int? targetHoldingId,
    required String date,
    required String name,
    required String amount,
    required double exchangeRate,
  }) async {
    final sourceCashAccountId = sourceHoldingId.abs();
    if (!exchangeRate.isFinite || exchangeRate <= 0) {
      throw StateError('환율은 유한한 양수여야 합니다.');
    }
    final sourceAmount = _parseTransactionNumber(amount).abs();
    if (!sourceAmount.isFinite || sourceAmount <= 0) {
      throw StateError('환전 금액은 0보다 커야 합니다.');
    }
    final normalizedDate = _normalizeStoredDateKey(date);
    late final int sourceTransactionId;
    await transaction(() async {
      await _requireActiveAssets([assetId]);
      await _requireActiveHolding(sourceHoldingId);
      if (targetHoldingId != null) await _requireActiveHolding(targetHoldingId);
      final sourceAccount =
          await (select(cashAccounts)..where(
                (table) =>
                    table.id.equals(sourceCashAccountId) &
                    table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (sourceAccount == null) {
        throw StateError('원본 현금 계좌를 찾을 수 없습니다.');
      }

      final sourceCurrency = sourceAccount.currencyCode;
      final targetCurrency = switch (sourceCurrency) {
        'KRW' => 'USD',
        'USD' => 'KRW',
        _ => throw StateError('지원하지 않는 통화입니다: $sourceCurrency'),
      };

      final targetAmount = sourceCurrency == 'KRW'
          ? sourceAmount / exchangeRate
          : sourceAmount * exchangeRate;
      if (!targetAmount.isFinite || targetAmount <= 0) {
        throw StateError('환전 후 금액이 유효하지 않습니다.');
      }

      await _ensureSufficientCashBalance(
        cashAccountId: sourceCashAccountId,
        type: '환전',
        amount: _formatPlainNumber(-sourceAmount),
      );

      final targetAccountQuery = select(cashAccounts)
        ..where(
          (table) =>
              table.assetId.equals(assetId) &
              table.currencyCode.equals(targetCurrency) &
              table.deletedAt.isNull() &
              (targetHoldingId == null
                  ? const Constant(true)
                  : table.id.equals(targetHoldingId.abs())),
        )
        ..orderBy([
          (table) => OrderingTerm.asc(table.sortOrder),
          (table) => OrderingTerm.asc(table.id),
        ])
        ..limit(1);
      final targetAccount = await targetAccountQuery.getSingleOrNull();
      if (targetHoldingId != null &&
          (targetAccount == null || sourceAccount.assetId != assetId)) {
        throw StateError('같은 자산군의 $targetCurrency 현금 계좌를 선택해 주세요.');
      }
      final targetCashAccountId =
          targetAccount?.id ??
          await _insertCashAccount(
            assetId: assetId,
            currencyCode: targetCurrency,
            name: '$targetCurrency 현금 계좌',
            note: '',
            balance: 0,
          );

      final sourceSortQuery = selectOnly(transactionEvents)
        ..addColumns([transactionEvents.sortOrder.max()])
        ..where(transactionEvents.deletedAt.isNull());
      final sourceMax =
          (await sourceSortQuery.getSingleOrNull())?.read(
            transactionEvents.sortOrder.max(),
          ) ??
          -1;
      final targetMax = sourceMax;

      sourceTransactionId = await _createLedgerFxExchangeWithLegacyMirror(
        sourceAssetId: assetId,
        sourceCashAccountId: sourceCashAccountId,
        targetCashAccountId: targetCashAccountId,
        date: normalizedDate,
        name: name,
        sourceAmount: sourceAmount,
        targetAmount: targetAmount,
        exchangeRate: exchangeRate,
        sourceSortOrder: sourceMax + 1,
        targetSortOrder: targetMax + 1,
      );
      await _normalizeLedgerTransactionNames(sourceTransactionId);
    });
    await refreshTodaySnapshot();
    return -sourceTransactionId;
  }

  Future<int> createTransaction({
    required int assetId,
    required int holdingId,
    required String date,
    required String type,
    required String name,
    required String amount,
    required String quantity,
    bool includeInCalculations = true,
    double? manualRealizedProfitAmount,
    double? tradeFxRate,
    int? incomeCashAccountId,
  }) async {
    final normalizedDate = _normalizeStoredDateKey(date);
    if (holdingId < 0) {
      final normalizedType = _normalizeTransactionType(type);
      final rawAmount = amount.trim().isNotEmpty
          ? amount.trim()
          : quantity.trim();
      final savedAmount = _storedCashTransactionAmount(
        type: normalizedType,
        amount: rawAmount,
      );
      if (_parseTransactionNumber(savedAmount) == 0) {
        throw StateError('거래 금액은 0보다 커야 합니다.');
      }
      final maxQuery = selectOnly(transactionEvents)
        ..addColumns([transactionEvents.sortOrder.max()])
        ..where(transactionEvents.deletedAt.isNull());
      final currentMax =
          (await maxQuery.getSingleOrNull())?.read(
            transactionEvents.sortOrder.max(),
          ) ??
          -1;

      late final int insertedId;
      await transaction(() async {
        await _requireActiveAssets([assetId]);
        await _requireActiveHolding(holdingId);
        if (includeInCalculations) {
          await _ensureSufficientCashBalance(
            cashAccountId: holdingId.abs(),
            type: normalizedType,
            amount: savedAmount,
          );
          insertedId = await _createLedgerCashFlowWithLegacyMirror(
            assetId: assetId,
            cashAccountId: holdingId.abs(),
            date: normalizedDate,
            type: normalizedType,
            name: name,
            amount: savedAmount,
            sortOrder: currentMax + 1,
          );
        } else {
          insertedId = await _createRecordOnlyCashFlow(
            assetId: assetId,
            cashAccountId: holdingId.abs(),
            date: normalizedDate,
            type: normalizedType,
            name: name,
            amount: savedAmount,
            sortOrder: currentMax + 1,
          );
        }
        await _normalizeLedgerTransactionNames(insertedId);
      });
      await refreshTodaySnapshot();
      return -insertedId;
    }

    late final int insertedId;
    final normalizedType = _normalizeTransactionType(type);
    final parsedAmount = _parseTransactionNumber(amount);
    final parsedQuantity = _parseTransactionNumber(quantity);
    if ((normalizedType == '매수' || normalizedType == '매도') &&
        (parsedAmount <= 0 || parsedQuantity <= 0)) {
      throw StateError('매수/매도 거래는 단가와 수량을 0보다 크게 입력해야 합니다.');
    }
    if ((normalizedType == '배당' || normalizedType == '이자') &&
        parsedAmount <= 0) {
      throw StateError('배당/이자 거래는 금액을 0보다 크게 입력해야 합니다.');
    }
    final storedAmount = parsedAmount > 0
        ? _formatPlainAmount(parsedAmount.abs())
        : amount.trim();
    final storedQuantity = parsedQuantity > 0
        ? formatPlainQuantity(parsedQuantity.abs())
        : quantity.trim();
    await transaction(() async {
      await _requireActiveAssets([assetId]);
      await _requireActiveHolding(holdingId);
      if (incomeCashAccountId != null) {
        await _requireActiveHolding(-incomeCashAccountId.abs());
      }
      final maxQuery = selectOnly(transactionEvents)
        ..addColumns([transactionEvents.sortOrder.max()])
        ..where(transactionEvents.deletedAt.isNull());
      final currentMax =
          (await maxQuery.getSingleOrNull())?.read(
            transactionEvents.sortOrder.max(),
          ) ??
          -1;

      if (includeInCalculations) {
        await _ensureHoldingOpeningLedgerLine(holdingId);
        await _ensureSufficientHoldingQuantityForSell(
          holdingId: holdingId,
          type: normalizedType,
          quantity: storedQuantity,
        );
        await _ensureSufficientSettlementCashForBuy(
          assetId: assetId,
          holdingId: holdingId,
          type: normalizedType,
          amount: storedAmount,
          quantity: storedQuantity,
        );
        insertedId = await _createLedgerInvestmentWithLegacyMirror(
          assetId: assetId,
          holdingId: holdingId,
          date: normalizedDate,
          type: normalizedType,
          name: name,
          amount: storedAmount,
          quantity: storedQuantity,
          sortOrder: currentMax + 1,
          manualRealizedProfitAmount: manualRealizedProfitAmount,
          tradeFxRate: tradeFxRate,
          incomeCashAccountId: incomeCashAccountId,
        );
      } else {
        insertedId = await _createRecordOnlyInvestment(
          assetId: assetId,
          holdingId: holdingId,
          date: normalizedDate,
          type: normalizedType,
          name: name,
          amount: storedAmount,
          quantity: storedQuantity,
          sortOrder: currentMax + 1,
          manualRealizedProfitAmount: manualRealizedProfitAmount,
          tradeFxRate: tradeFxRate,
        );
      }
      await _normalizeLedgerTransactionNames(insertedId);
    });
    if (includeInCalculations) {
      final parityIssues = await fetchLedgerStateParityIssues();
      if (parityIssues.any(
        (issue) =>
            (issue.kind == 'holding_quantity' && issue.id == holdingId) ||
            issue.kind == 'cash_balance',
      )) {
        await _refreshNormalizedLedgerFromLegacyScope(
          investmentHoldingIds: {holdingId},
          markDirty: true,
          softDeleteOldLedger: true,
        );
      }
    }
    await refreshTodaySnapshot();
    return insertedId;
  }

  Future<void> updateTransactionItem(TransactionItem item) async {
    if (item.ledgerEventId != null) {
      await replaceLedgerTransactionItem(item);
      return;
    }
    if (item.id == null) return;
    final ledgerEventId = await _activeLedgerEventIdForExternalId(item.id!);
    if (ledgerEventId != null) {
      await replaceLedgerTransactionItem(
        TransactionItem(
          id: item.id,
          clientId: item.clientId,
          assetId: item.assetId,
          holdingId: item.holdingId,
          date: item.date,
          type: item.type,
          name: item.name,
          amount: item.amount,
          quantity: item.quantity,
          unitPrice: item.unitPrice,
          quantityValue: item.quantityValue,
          grossAmount: item.grossAmount,
          cashFlowAmount: item.cashFlowAmount,
          realizedProfitAmount: item.realizedProfitAmount,
          realizedProfitSource: item.realizedProfitSource,
          ledgerEventId: ledgerEventId,
          ledgerLineId: item.ledgerLineId,
          ledgerKind: item.ledgerKind,
          ledgerAction: item.ledgerAction,
          legacySourceTable: item.legacySourceTable,
          legacySourceId: item.legacySourceId,
          counterpartyHoldingId: item.counterpartyHoldingId,
          includeInCalculations: item.includeInCalculations,
          flowCategory: item.flowCategory,
          fxRate: item.fxRate,
        ),
      );
      return;
    }
    final normalizedDate = _normalizeStoredDateKey(item.date);

    if (item.id! < 0) {
      final normalizedType = _normalizeTransactionType(item.type);
      final rawAmount = item.amount.trim().isNotEmpty
          ? item.amount.trim()
          : item.quantity.trim();
      final savedAmount = _storedCashTransactionAmount(
        type: normalizedType,
        amount: rawAmount,
      );
      if (_parseTransactionNumber(savedAmount) == 0) {
        throw StateError('거래 금액은 0보다 커야 합니다.');
      }
      await transaction(() async {
        final row = await (select(
          cashTransactions,
        )..where((table) => table.id.equals(item.id!.abs()))).getSingleOrNull();
        if (row == null) return;
        final linkedRow = row.linkedTransactionId == null
            ? null
            : await (select(cashTransactions)..where(
                    (table) =>
                        table.id.equals(row.linkedTransactionId!) &
                        table.deletedAt.isNull(),
                  ))
                  .getSingleOrNull();
        final sourceAccount =
            await (select(cashAccounts)
                  ..where((table) => table.id.equals(row.cashAccountId)))
                .getSingleOrNull();
        if (sourceAccount == null) {
          throw StateError('현금 계좌를 찾을 수 없습니다.');
        }

        await _ensureSufficientCashBalance(
          cashAccountId: row.cashAccountId,
          type: normalizedType,
          amount: savedAmount,
          excludedTransactionIds: {row.id},
        );

        await (update(
          cashTransactions,
        )..where((table) => table.id.equals(item.id!.abs()))).write(
          CashTransactionsCompanion(
            dirty: const Value(true),
            lastModifiedAt: Value(_syncTimestamp()),
            date: Value(normalizedDate),
            type: Value(normalizedType),
            name: Value(item.name),
            amount: Value(savedAmount),
            linkedTransactionId: Value(
              linkedRow == null ||
                      normalizedType == '이체' ||
                      normalizedType == '환전'
                  ? row.linkedTransactionId
                  : null,
            ),
          ),
        );
        await _recalculateCashAccountFromTransactions(row.cashAccountId);
        if (linkedRow != null) {
          if (normalizedType == '이체' || normalizedType == '환전') {
            final sourceAmount = _parseTransactionNumber(savedAmount).abs();
            var linkedAmount = sourceAmount;
            if (normalizedType == '환전') {
              final exchangeRate = double.tryParse(item.quantity.trim());
              if (exchangeRate != null && exchangeRate > 0) {
                linkedAmount = sourceAccount.currencyCode == 'KRW'
                    ? sourceAmount / exchangeRate
                    : sourceAmount * exchangeRate;
              } else {
                final previousSourceAmount = _parseTransactionNumber(
                  row.amount,
                ).abs();
                final previousTargetAmount = _parseTransactionNumber(
                  linkedRow.amount,
                ).abs();
                linkedAmount =
                    previousSourceAmount > 0 && previousTargetAmount > 0
                    ? sourceAmount * previousTargetAmount / previousSourceAmount
                    : previousTargetAmount;
              }
            }
            await (update(
              cashTransactions,
            )..where((table) => table.id.equals(linkedRow.id))).write(
              CashTransactionsCompanion(
                dirty: const Value(true),
                lastModifiedAt: Value(_syncTimestamp()),
                date: Value(normalizedDate),
                type: const Value('입금'),
                name: Value(item.name),
                amount: Value(_formatPlainNumber(linkedAmount)),
              ),
            );
          } else {
            await _softDeleteByIds('cash_transactions', [linkedRow.id]);
          }
          await _recalculateCashAccountFromTransactions(
            linkedRow.cashAccountId,
          );
        }
        await _deleteLedgerEventsForLegacySources(
          sourceTable: 'cash_transactions',
          sourceIds: [row.id],
          softDelete: true,
          markDirty: true,
        );
        if (normalizedType == '이체' || normalizedType == '환전') {
          await _insertLedgerForLegacyCashPair(
            sourceCashTransactionId: row.id,
            markDirty: true,
          );
        } else {
          await _insertLedgerForLegacyCashTransaction(
            cashTransactionId: row.id,
            markDirty: true,
          );
        }
      });
      await refreshTodaySnapshot();
      return;
    }

    final updatedHoldingIds = <int>{};
    await transaction(() async {
      final existing = await (select(
        transactions,
      )..where((table) => table.id.equals(item.id!))).getSingleOrNull();
      if (existing == null) return;
      final normalizedType = _normalizeTransactionType(item.type);
      final parsedAmount = _parseTransactionNumber(item.amount);
      final parsedQuantity = _parseTransactionNumber(item.quantity);
      if ((normalizedType == '매수' || normalizedType == '매도') &&
          (parsedAmount <= 0 || parsedQuantity <= 0)) {
        throw StateError('매수/매도 거래는 단가와 수량을 0보다 크게 입력해야 합니다.');
      }
      if ((normalizedType == '배당' || normalizedType == '이자') &&
          parsedAmount <= 0) {
        throw StateError('배당/이자 거래는 금액을 0보다 크게 입력해야 합니다.');
      }
      final storedAmount = parsedAmount > 0
          ? _formatPlainAmount(parsedAmount.abs())
          : item.amount.trim();
      final storedQuantity = parsedQuantity > 0
          ? formatPlainQuantity(parsedQuantity.abs())
          : item.quantity.trim();
      final assetId = item.assetId ?? existing.assetId ?? 0;
      final holdingId = item.holdingId ?? existing.holdingId;
      if (existing.holdingId != null) {
        updatedHoldingIds.add(existing.holdingId!);
      }
      if (holdingId != null) {
        updatedHoldingIds.add(holdingId);
      }

      if (holdingId != null) {
        await _ensureSufficientHoldingQuantityForSell(
          holdingId: holdingId,
          type: normalizedType,
          quantity: storedQuantity,
          editingAssetTransactionId: item.id,
        );
        await _ensureSufficientSettlementCashForBuy(
          assetId: assetId,
          holdingId: holdingId,
          type: normalizedType,
          amount: storedAmount,
          quantity: storedQuantity,
          editingAssetTransactionId: item.id,
        );
      }

      await (update(
        transactions,
      )..where((table) => table.id.equals(item.id!))).write(
        TransactionsCompanion(
          dirty: const Value(true),
          lastModifiedAt: Value(_syncTimestamp()),
          date: Value(normalizedDate),
          assetId: Value(assetId),
          holdingId: Value(holdingId),
          type: Value(normalizedType),
          name: Value(item.name),
          amount: Value(storedAmount),
          quantity: Value(storedQuantity),
        ),
      );

      if (holdingId != null) {
        await _recalculateHoldingFromTransactions(holdingId);
        if (_shouldSyncHoldingTransactionWithCash(normalizedType)) {
          await _upsertLinkedCashTransactionForHoldingTrade(
            assetTransactionId: item.id!,
            assetId: assetId,
            holdingId: holdingId,
            date: normalizedDate,
            type: normalizedType,
            name: item.name,
            amount: storedAmount,
            quantity: storedQuantity,
          );
        } else {
          await _deleteLinkedCashTransactionForHoldingTrade(item.id!);
        }
      }
    });
    await _refreshSnapshotAndLedgerAfterLegacyMutation(
      investmentHoldingIds: updatedHoldingIds,
    );
  }

  Future<int?> _activeLedgerEventIdForExternalId(int id) async {
    final eventId = id.abs();
    final row =
        await (select(transactionEvents)..where(
              (table) => table.id.equals(eventId) & table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (row != null) return row.id;
    final replacement =
        await (select(transactionEvents)..where(
              (table) =>
                  table.legacySourceTable.equals('transaction_events') &
                  table.legacySourceId.equals(eventId) &
                  table.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    return replacement?.id;
  }

  Future<int?> _activeLedgerEventIdForItem(TransactionItem item) async {
    final explicitEventId = item.ledgerEventId;
    if (explicitEventId != null) {
      final row =
          await (select(transactionEvents)..where(
                (table) =>
                    table.id.equals(explicitEventId) & table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (row != null) return row.id;
    }

    final clientId = item.clientId?.trim() ?? '';
    if (clientId.isNotEmpty) {
      final row =
          await (select(transactionEvents)..where(
                (table) =>
                    table.clientId.equals(clientId) & table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (row != null) return row.id;
    }

    final externalId = item.id;
    if (externalId != null) {
      return _activeLedgerEventIdForExternalId(externalId);
    }
    return null;
  }

  Future<int?> replaceLedgerTransactionItem(TransactionItem item) =>
      transaction(() => _replaceLedgerTransactionItemInTransaction(item));

  Future<int?> _replaceLedgerTransactionItemInTransaction(
    TransactionItem item,
  ) async {
    final eventId = await _activeLedgerEventIdForItem(item);
    if (eventId == null) return null;
    await _requireActiveLedgerEvent(eventId);

    final originalEvent = await (select(
      transactionEvents,
    )..where((table) => table.id.equals(eventId))).getSingle();
    if (_holdingMoveKinds.contains(originalEvent.kind)) {
      return null;
    }
    final lineRows = await customSelect(
      '''
      SELECT
        id,
        asset_id,
        holding_id,
        cash_account_id,
        action,
        cash_delta
      FROM transaction_lines
      WHERE event_id = ?
        AND deleted_at IS NULL
      ORDER BY sort_order ASC, id ASC
    ''',
      variables: [Variable.withInt(eventId)],
      readsFrom: {transactionLines},
    ).get();
    if (lineRows.isEmpty) return null;

    int? primaryHoldingId;
    int? primaryCashAccountId;
    int? primaryAssetId;
    for (final row in lineRows) {
      primaryHoldingId ??= row.read<int?>('holding_id');
      primaryCashAccountId ??= row.read<int?>('cash_account_id');
      primaryAssetId ??= row.read<int?>('asset_id');
    }
    if (primaryAssetId == null) return null;

    final affectedHoldingIds = lineRows
        .map((row) => row.read<int?>('holding_id'))
        .whereType<int>()
        .toSet();
    final affectedCashAccountIds = lineRows
        .map((row) => row.read<int?>('cash_account_id'))
        .whereType<int>()
        .toSet();

    await _softDeleteByIds('transaction_lines', [
      for (final row in lineRows) row.read<int>('id'),
    ]);
    await _softDeleteByIds('transaction_events', [eventId]);
    for (final holdingId in affectedHoldingIds) {
      await _recalculateHoldingFromLedgerLines(
        holdingId,
        zeroWhenNoLines: true,
      );
    }
    for (final cashAccountId in affectedCashAccountIds) {
      await _recalculateCashAccountFromLedgerLines(cashAccountId);
    }

    final normalizedType = _normalizeTransactionType(item.type);
    Future<void> markReplacement(int newExternalId) async {
      final newEventId = newExternalId.abs();
      final newEvent = await (select(
        transactionEvents,
      )..where((table) => table.id.equals(newEventId))).getSingle();
      await (update(
        transactionEvents,
      )..where((table) => table.id.equals(newEventId))).write(
        TransactionEventsCompanion(
          legacySourceTable: const Value('transaction_events'),
          legacySourceId: Value(eventId),
          memo: Value(mergeTransactionMemos(originalEvent.memo, newEvent.memo)),
          dirty: const Value(true),
          lastModifiedAt: Value(_syncTimestamp()),
        ),
      );
    }

    final requestedHoldingId = item.holdingId;
    final requestedHoldingRow =
        requestedHoldingId != null && requestedHoldingId > 0
        ? await (select(holdings)..where(
                (table) =>
                    table.id.equals(requestedHoldingId) &
                    table.deletedAt.isNull(),
              ))
              .getSingleOrNull()
        : null;
    final requestedCashAccountRow =
        requestedHoldingId != null && requestedHoldingId < 0
        ? await (select(cashAccounts)..where(
                (table) =>
                    table.id.equals(requestedHoldingId.abs()) &
                    table.deletedAt.isNull(),
              ))
              .getSingleOrNull()
        : null;
    if (primaryHoldingId != null) {
      final targetHoldingId = requestedHoldingRow?.id ?? primaryHoldingId;
      final targetAssetId = targetHoldingId == primaryHoldingId
          ? primaryAssetId
          : requestedHoldingRow!.assetId;
      final newId = await createTransaction(
        assetId: targetAssetId,
        holdingId: targetHoldingId,
        date: item.date,
        type: normalizedType,
        name: item.name,
        amount: item.amount,
        quantity: item.quantity,
        includeInCalculations: item.includeInCalculations,
        manualRealizedProfitAmount: item.realizedProfitSource == 'manual'
            ? item.realizedProfitAmount
            : null,
        tradeFxRate: item.fxRate,
        incomeCashAccountId:
            item.includeInCalculations &&
                (normalizedType == '배당' || normalizedType == '이자')
            ? (item.counterpartyHoldingId == 0
                  ? null
                  : item.counterpartyHoldingId?.abs() ??
                        (originalEvent.kind == 'income'
                            ? primaryCashAccountId
                            : null))
            : null,
      );
      for (final holdingId in {...affectedHoldingIds, targetHoldingId}) {
        await _checkHoldingSplitBalance(holdingId);
      }
      await markReplacement(newId);
      return newId.abs();
    }

    if (primaryCashAccountId == null) return null;
    final requestedCashAccountId =
        requestedCashAccountRow?.id ?? primaryCashAccountId;
    final requestedCashAssetId =
        requestedCashAccountRow?.assetId ?? primaryAssetId;
    if (!item.includeInCalculations) {
      final newId = await createTransaction(
        assetId: requestedCashAssetId,
        holdingId: -requestedCashAccountId,
        date: item.date,
        type: normalizedType,
        name: item.name,
        amount: item.amount,
        quantity: item.quantity,
        includeInCalculations: false,
      );
      await markReplacement(newId);
      return newId.abs();
    }
    if (normalizedType == '이체') {
      final cashAccountIds = lineRows
          .map((row) => row.read<int?>('cash_account_id'))
          .whereType<int>()
          .toSet()
          .toList(growable: false);
      if (cashAccountIds.length < 2) {
        throw StateError('이체 대상 현금 계좌를 찾을 수 없습니다.');
      }
      final requestedTargetHoldingId = item.counterpartyHoldingId;
      final targetCashAccountId =
          requestedTargetHoldingId != null && requestedTargetHoldingId < 0
          ? requestedTargetHoldingId.abs()
          : cashAccountIds.firstWhere(
              (id) => id != primaryCashAccountId,
              orElse: () => cashAccountIds.last,
            );
      final newId = await createCashTransfer(
        assetId: requestedCashAssetId,
        sourceHoldingId: -requestedCashAccountId,
        targetHoldingId: -targetCashAccountId,
        date: item.date,
        name: item.name,
        amount: item.amount,
      );
      await markReplacement(newId);
      return newId.abs();
    }
    if (normalizedType == '환전') {
      final exchangeRate =
          double.tryParse(item.quantity.trim()) ??
          await fetchLinkedCashExchangeRate(-eventId) ??
          0;
      var targetHoldingId = item.counterpartyHoldingId;
      if (targetHoldingId == null &&
          requestedCashAccountId == primaryCashAccountId) {
        final originalTarget = lineRows
            .where(
              (row) =>
                  row.read<String>('action') == 'fx_in' &&
                  row.read<int?>('asset_id') == requestedCashAssetId,
            )
            .firstOrNull
            ?.read<int?>('cash_account_id');
        if (originalTarget != null) {
          targetHoldingId = await resolveCashHoldingId(
            holdingId: -originalTarget,
          );
        }
      }
      final newId = await createCashExchange(
        assetId: requestedCashAssetId,
        sourceHoldingId: -requestedCashAccountId,
        targetHoldingId: targetHoldingId,
        date: item.date,
        name: item.name,
        amount: item.amount,
        exchangeRate: exchangeRate,
      );
      await markReplacement(newId);
      return newId.abs();
    }
    final newId = await createTransaction(
      assetId: requestedCashAssetId,
      holdingId: -requestedCashAccountId,
      date: item.date,
      type: normalizedType,
      name: item.name,
      amount: item.amount,
      quantity: item.quantity,
      includeInCalculations: item.includeInCalculations,
    );
    await markReplacement(newId);
    return newId.abs();
  }

  Future<void> deleteTransactionItem(int transactionId) async {
    final ledgerEventId = await _activeLedgerEventIdForExternalId(
      transactionId,
    );
    if (ledgerEventId != null) {
      await deleteLedgerTransactionItem(
        TransactionItem(
          id: transactionId,
          date: '',
          type: '',
          name: '',
          amount: '',
          quantity: '',
          ledgerEventId: ledgerEventId,
        ),
      );
      return;
    }
    if (transactionId < 0) {
      await transaction(() async {
        final row =
            await (select(cashTransactions)..where(
                  (table) =>
                      table.id.equals(transactionId.abs()) &
                      table.deletedAt.isNull(),
                ))
                .getSingleOrNull();
        if (row == null) return;
        final linkedTransactionId = row.linkedTransactionId;
        final linkedRow = linkedTransactionId == null
            ? null
            : await (select(cashTransactions)..where(
                    (table) =>
                        table.id.equals(linkedTransactionId) &
                        table.deletedAt.isNull(),
                  ))
                  .getSingleOrNull();
        await _requireActiveAssets([row.assetId, linkedRow?.assetId]);
        await _softDeleteByIds('cash_transactions', [transactionId.abs()]);
        if (linkedTransactionId != null) {
          await _softDeleteByIds('cash_transactions', [linkedTransactionId]);
        }
        await _recalculateCashAccountFromTransactions(row.cashAccountId);
        if (linkedRow != null) {
          await _recalculateCashAccountFromTransactions(
            linkedRow.cashAccountId,
          );
        }
        await _deleteLedgerEventsForLegacySources(
          sourceTable: 'cash_transactions',
          sourceIds: [row.id],
          softDelete: true,
          markDirty: true,
        );
      });
      await refreshTodaySnapshot();
      return;
    }
    final deletedHoldingIds = <int>{};
    await transaction(() async {
      final existing =
          await (select(transactions)..where(
                (table) =>
                    table.id.equals(transactionId) & table.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (existing == null) return;
      await _requireActiveAssets([existing.assetId]);
      if (existing.holdingId != null) {
        await _requireActiveHolding(existing.holdingId!);
      }

      await _deleteLinkedCashTransactionForHoldingTrade(transactionId);
      await _softDeleteByIds('transactions', [transactionId]);

      final holdingId = existing.holdingId;
      if (holdingId != null) {
        deletedHoldingIds.add(holdingId);
        await _recalculateHoldingFromTransactions(holdingId);
      }
    });
    await _refreshSnapshotAndLedgerAfterLegacyMutation(
      investmentHoldingIds: deletedHoldingIds,
    );
  }

  Future<void> deleteLedgerTransactionItem(TransactionItem item) async {
    final eventId = await _activeLedgerEventIdForItem(item);
    if (eventId == null) {
      final transactionId = item.id;
      if (transactionId != null) {
        await deleteTransactionItem(transactionId);
      }
      return;
    }

    final affectedHoldingIds = <int>{};
    final affectedCashAccountIds = <int>{};
    final legacyInvestmentIds = <int>{};
    final legacyCashIds = <int>{};

    await transaction(() async {
      await _requireActiveLedgerEvent(eventId);
      final lineRows = await customSelect(
        '''
          SELECT
            id,
            holding_id,
            cash_account_id,
            legacy_source_table,
            legacy_source_id
          FROM transaction_lines
          WHERE event_id = ?
            AND deleted_at IS NULL
        ''',
        variables: [Variable.withInt(eventId)],
        readsFrom: {transactionLines},
      ).get();

      final eventRow = await (select(
        transactionEvents,
      )..where((table) => table.id.equals(eventId))).getSingleOrNull();
      if (eventRow == null || eventRow.deletedAt != null ||
          _holdingMoveKinds.contains(eventRow.kind)) {
        return;
      }

      for (final row in lineRows) {
        final holdingId = row.read<int?>('holding_id');
        final cashAccountId = row.read<int?>('cash_account_id');
        if (holdingId != null) affectedHoldingIds.add(holdingId);
        if (cashAccountId != null) affectedCashAccountIds.add(cashAccountId);

        final legacyTable = row.read<String?>('legacy_source_table');
        final legacyId = row.read<int?>('legacy_source_id');
        if (legacyTable == 'transactions' && legacyId != null) {
          legacyInvestmentIds.add(legacyId);
        } else if (legacyTable == 'cash_transactions' && legacyId != null) {
          legacyCashIds.add(legacyId);
        }
      }

      if (eventRow.legacySourceTable == 'transactions' &&
          eventRow.legacySourceId != null) {
        legacyInvestmentIds.add(eventRow.legacySourceId!);
      } else if (eventRow.legacySourceTable == 'cash_transactions' &&
          eventRow.legacySourceId != null) {
        legacyCashIds.add(eventRow.legacySourceId!);
      }

      for (final transactionId in legacyInvestmentIds) {
        await _deleteLinkedCashTransactionForHoldingTrade(transactionId);
      }
      await _softDeleteByIds('transactions', legacyInvestmentIds.toList());

      if (legacyCashIds.isNotEmpty) {
        final linkedRows =
            await (select(cashTransactions)..where(
                  (table) =>
                      table.id.isIn(legacyCashIds.toList()) &
                      table.deletedAt.isNull(),
                ))
                .get();
        for (final row in linkedRows) {
          if (row.linkedTransactionId != null) {
            legacyCashIds.add(row.linkedTransactionId!);
          }
          affectedCashAccountIds.add(row.cashAccountId);
        }
        await _softDeleteByIds('cash_transactions', legacyCashIds.toList());
      }

      await _softDeleteByIds('transaction_lines', [
        for (final row in lineRows) row.read<int>('id'),
      ]);
      await _softDeleteByIds('transaction_events', [eventId]);
      for (final holdingId in affectedHoldingIds) {
        await _checkHoldingSplitBalance(holdingId);
        await _recalculateHoldingFromLedgerLines(holdingId, zeroWhenNoLines: true);
      }
      for (final cashAccountId in affectedCashAccountIds) {
        await _recalculateCashAccountFromLedgerLines(cashAccountId);
      }
    });

    await refreshTodaySnapshot();
  }

  Future<void> _checkHoldingSplitBalance(int holdingId) async {
    final invalid = await customSelect(
      '''
      SELECT 1 AS invalid
      FROM transaction_lines line
      JOIN transaction_events event ON event.id = line.event_id
      WHERE line.holding_id = ? AND line.deleted_at IS NULL
        AND event.deleted_at IS NULL AND event.source NOT IN ('history_display', 'record_only')
      GROUP BY line.holding_id
      HAVING MAX(CASE WHEN event.kind IN ('holding_split', 'holding_merge', 'holding_reversal', 'holding_return') THEN 1 ELSE 0 END) = 1
        AND (SUM(line.quantity_delta) < ? OR SUM(line.cost_basis_delta) < -0.0001
          OR SUM(line.cost_basis_source_delta) < -0.0001)
      ''',
      variables: [
        Variable.withInt(holdingId),
        Variable.withReal(-moneyfyQuantityTolerance),
      ],
      readsFrom: {transactionEvents, transactionLines},
    ).getSingleOrNull();
    if (invalid != null) {
      throw StateError('이미 이동한 수량이나 원가보다 보유분이 줄어드는 거래 변경입니다.');
    }
  }

  Future<void> _recalculateHoldingFromTransactions(
    int holdingId, {
    bool markDirty = true,
  }) async {
    final holdingRow = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holdingRow == null) return;

    final assetRow = await (select(
      assets,
    )..where((table) => table.id.equals(holdingRow.assetId))).getSingleOrNull();
    if (assetRow == null) return;

    final allTransactionRows = await (select(
      transactions,
    )..where((table) => table.holdingId.equals(holdingId))).get();
    final transactionRows = allTransactionRows
        .where((row) => row.deletedAt == null)
        .toList(growable: false);
    transactionRows.sort(_compareTransactions);

    final isCashLike = assetRow.assetType == '현금';
    final preservedCurrentPrice = isCashLike && holdingRow.currentPrice == 0
        ? 1.0
        : holdingRow.currentPrice;
    final cashUnitPrice = holdingRow.averagePrice == 0
        ? (preservedCurrentPrice == 0 ? 1.0 : preservedCurrentPrice)
        : holdingRow.averagePrice;
    final hasAcquisitionTransaction = transactionRows.any((row) {
      final type = _normalizeTransactionType(row.type);
      return type == '매수' || type == '입금';
    });

    var quantity = 0.0;
    var totalCost = 0.0;
    var averagePrice = isCashLike ? cashUnitPrice : 0.0;

    if (allTransactionRows.isEmpty &&
        !hasAcquisitionTransaction &&
        holdingRow.quantity > 0) {
      quantity = holdingRow.quantity;
      averagePrice = holdingRow.averagePrice > 0
          ? holdingRow.averagePrice
          : (preservedCurrentPrice > 0 ? preservedCurrentPrice : averagePrice);
      totalCost = quantity * averagePrice;
    }

    for (final row in transactionRows) {
      final amount = _parseTransactionNumber(row.amount);
      final transactionQuantity = _parseTransactionNumber(row.quantity);
      final normalizedValues = _normalizedTransactionValues(
        type: row.type,
        amount: row.amount,
        quantity: row.quantity,
        averageCostBasis: averagePrice,
      );
      await (update(
        transactions,
      )..where((table) => table.id.equals(row.id))).write(
        TransactionsCompanion(
          unitPrice: Value(normalizedValues.unitPrice),
          quantityValue: Value(normalizedValues.quantityValue),
          grossAmount: Value(normalizedValues.grossAmount),
          cashFlowAmount: Value(normalizedValues.cashFlowAmount),
          realizedProfitAmount: Value(normalizedValues.realizedProfitAmount),
        ),
      );

      if (isCashLike) {
        final delta = amount != 0 ? amount : transactionQuantity;
        if (delta <= 0) continue;

        switch (_normalizeTransactionType(row.type)) {
          case '매수':
          case '입금':
            quantity += delta;
            break;
          case '매도':
          case '출금':
            quantity = (quantity - delta)
                .clamp(0.0, double.infinity)
                .toDouble();
            break;
        }
        totalCost = quantity * cashUnitPrice;
        averagePrice = quantity == 0 ? cashUnitPrice : totalCost / quantity;
        continue;
      }

      switch (_normalizeTransactionType(row.type)) {
        case '초기':
        case '매수':
          final deltaQuantity = transactionQuantity;
          if (deltaQuantity <= 0) continue;
          final addedCost = amount > 0
              ? amount * deltaQuantity
              : (averagePrice > 0
                    ? averagePrice * deltaQuantity
                    : preservedCurrentPrice * deltaQuantity);
          quantity += deltaQuantity;
          totalCost += addedCost;
          averagePrice = quantity == 0 ? 0 : totalCost / quantity;
          break;
        case '매도':
          final deltaQuantity = transactionQuantity <= 0
              ? 0.0
              : transactionQuantity.clamp(0.0, quantity).toDouble();
          if (deltaQuantity <= 0 || quantity <= 0) continue;
          totalCost -= averagePrice * deltaQuantity;
          quantity -= deltaQuantity;
          if (isEffectivelyZeroQuantity(quantity)) {
            quantity = 0;
            totalCost = 0;
            averagePrice = 0;
          } else {
            averagePrice = totalCost / quantity;
          }
          break;
        case '입금':
          final deltaQuantity = transactionQuantity > 0
              ? transactionQuantity
              : (preservedCurrentPrice > 0
                    ? amount / preservedCurrentPrice
                    : 0.0);
          if (deltaQuantity <= 0) continue;
          final addedCost = amount > 0
              ? amount * deltaQuantity
              : averagePrice * deltaQuantity;
          quantity += deltaQuantity;
          totalCost += addedCost;
          averagePrice = quantity == 0 ? 0 : totalCost / quantity;
          break;
        case '출금':
          final rawQuantity = transactionQuantity > 0
              ? transactionQuantity
              : (preservedCurrentPrice > 0
                    ? amount / preservedCurrentPrice
                    : 0.0);
          final deltaQuantity = rawQuantity.clamp(0.0, quantity).toDouble();
          if (deltaQuantity <= 0 || quantity <= 0) continue;
          totalCost -= averagePrice * deltaQuantity;
          quantity -= deltaQuantity;
          if (isEffectivelyZeroQuantity(quantity)) {
            quantity = 0;
            totalCost = 0;
            averagePrice = 0;
          } else {
            averagePrice = totalCost / quantity;
          }
          break;
      }
    }

    await (update(
      holdings,
    )..where((table) => table.id.equals(holdingId))).write(
      HoldingsCompanion(
        dirty: markDirty ? const Value(true) : const Value.absent(),
        lastModifiedAt: markDirty
            ? Value(_syncTimestamp())
            : const Value.absent(),
        quantity: Value(quantity),
        averagePrice: Value(averagePrice),
        averagePriceSource: isCashLike || holdingRow.currencyCode != 'USD'
            ? Value(averagePrice)
            : const Value.absent(),
        averagePriceKrw: Value(averagePrice),
        averagePurchaseFxRate: isCashLike || holdingRow.currencyCode != 'USD'
            ? const Value(1)
            : const Value.absent(),
        costBasisKrw: Value(totalCost),
        currentPrice: Value(
          isCashLike && preservedCurrentPrice == 0
              ? 1.0
              : preservedCurrentPrice,
        ),
      ),
    );
    await _refreshAssetSummary(holdingRow.assetId, markDirty: markDirty);
  }

  Future<void> _recalculateHoldingFromLedgerLines(
    int holdingId, {
    bool markDirty = true,
    bool zeroWhenNoLines = false,
    bool refreshAssetSummary = true,
  }) async {
    final holdingRow = await (select(
      holdings,
    )..where((table) => table.id.equals(holdingId))).getSingleOrNull();
    if (holdingRow == null) return;

    final row = await customSelect(
      '''
        SELECT
          COUNT(*) AS line_count,
          COALESCE(SUM(tl.quantity_delta), 0) AS quantity,
          COALESCE(SUM(tl.cost_basis_delta), 0) AS cost_basis,
          COALESCE(SUM(tl.cost_basis_source_delta), 0) AS source_cost_basis
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('history_display', 'record_only')
          AND tl.holding_id = ?
      ''',
      variables: [Variable.withInt(holdingId)],
      readsFrom: {transactionEvents, transactionLines},
    ).getSingle();

    final lineCount = row.read<int>('line_count');
    if (lineCount == 0 && !zeroWhenNoLines) return;

    final quantity = row.read<double>('quantity');
    final costBasis = row.read<double>('cost_basis');
    final sourceCostBasis = row.read<double>('source_cost_basis');
    final averagePrice = isEffectivelyZeroQuantity(quantity)
        ? 0.0
        : costBasis / quantity;
    final averagePriceSource = isEffectivelyZeroQuantity(quantity)
        ? 0.0
        : sourceCostBasis / quantity;
    final averagePurchaseFxRate = sourceCostBasis <= 0
        ? (holdingRow.currencyCode == 'USD' ? 0.0 : 1.0)
        : costBasis / sourceCostBasis;

    await (update(
      holdings,
    )..where((table) => table.id.equals(holdingId))).write(
      HoldingsCompanion(
        dirty: markDirty ? const Value(true) : const Value.absent(),
        lastModifiedAt: markDirty
            ? Value(_syncTimestamp())
            : const Value.absent(),
        quantity: Value(isEffectivelyZeroQuantity(quantity) ? 0 : quantity),
        averagePrice: Value(averagePrice < 0 ? 0 : averagePrice),
        averagePriceSource: Value(
          averagePriceSource < 0 ? 0 : averagePriceSource,
        ),
        averagePriceKrw: Value(averagePrice < 0 ? 0 : averagePrice),
        averagePurchaseFxRate: Value(averagePurchaseFxRate),
        costBasisKrw: Value(costBasis < 0 ? 0 : costBasis),
      ),
    );
    if (refreshAssetSummary) {
      await _refreshAssetSummary(holdingRow.assetId, markDirty: markDirty);
    }
  }

  Future<void> _recalculateCashAccountFromTransactions(
    int cashAccountId, {
    bool markDirty = true,
  }) async {
    final account = await (select(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).getSingleOrNull();
    if (account == null) return;

    final rows =
        await (select(cashTransactions)
              ..where(
                (table) =>
                    table.cashAccountId.equals(cashAccountId) &
                    table.deletedAt.isNull(),
              )
              ..orderBy([
                (table) => OrderingTerm.asc(table.date),
                (table) => OrderingTerm.asc(table.sortOrder),
                (table) => OrderingTerm.asc(table.id),
              ]))
            .get();

    var balance = account.baseBalance;
    for (final row in rows) {
      final normalizedValues = _normalizedCashTransactionValues(
        type: row.type,
        amount: row.amount,
      );
      await (update(
        cashTransactions,
      )..where((table) => table.id.equals(row.id))).write(
        CashTransactionsCompanion(
          amountValue: Value(normalizedValues.grossAmount),
          cashFlowAmount: Value(normalizedValues.cashFlowAmount),
        ),
      );
      balance += _cashTransactionBalanceDelta(
        type: row.type,
        amount: row.amount,
      );
    }

    await (update(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).write(
      CashAccountsCompanion(
        dirty: markDirty ? const Value(true) : const Value.absent(),
        lastModifiedAt: markDirty
            ? Value(_syncTimestamp())
            : const Value.absent(),
        balance: Value(balance),
      ),
    );
    await _refreshAssetSummary(account.assetId, markDirty: markDirty);
  }

  Future<void> _recalculateCashAccountFromLedgerLines(
    int cashAccountId, {
    bool markDirty = true,
  }) async {
    final account = await (select(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).getSingleOrNull();
    if (account == null) return;

    final row = await customSelect(
      '''
        SELECT COALESCE(SUM(tl.cash_delta), 0) AS cash_delta
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source NOT IN ('history_display', 'record_only')
          AND tl.cash_account_id = ?
      ''',
      variables: [Variable.withInt(cashAccountId)],
      readsFrom: {transactionEvents, transactionLines},
    ).getSingle();

    final balance = account.baseBalance + row.read<double>('cash_delta');
    await (update(
      cashAccounts,
    )..where((table) => table.id.equals(cashAccountId))).write(
      CashAccountsCompanion(
        dirty: markDirty ? const Value(true) : const Value.absent(),
        lastModifiedAt: markDirty
            ? Value(_syncTimestamp())
            : const Value.absent(),
        balance: Value(balance),
      ),
    );
    await _refreshAssetSummary(account.assetId, markDirty: markDirty);
  }

  Future<void> saveTodaySnapshotIfMissing() async {
    // Snapshots are no longer generated on-device.
  }

  Future<void> refreshTodaySnapshot() async {
    // Snapshots are no longer generated on-device.
  }

  Future<Map<String, String?>> snapshotRevisions() async {
    if (!await _columnExists('daily_portfolio_snapshots', 'sync_revision')) {
      await _createCurrentTablesIfNeeded();
    }
    final rows = await customSelect(
      'SELECT snapshot_date, sync_revision FROM daily_portfolio_snapshots',
    ).get();
    return {
      for (final row in rows)
        _normalizeSnapshotDateKey(row.read<String>('snapshot_date')):
            row.readNullable<String>('sync_revision'),
    };
  }

  Future<int> importRemotePortfolioSnapshots(
    List<Map<String, dynamic>> snapshots, {
    List<String> removedDates = const [],
    String? ownerId,
    bool Function()? canApply,
  }) async {
    if (snapshots.isEmpty && removedDates.isEmpty) {
      return 0;
    }

    await _createCurrentTablesIfNeeded();

    final assetIdByClientId = {
      for (final row in await select(assets).get())
        if ((row.clientId ?? '').trim().isNotEmpty)
          row.clientId!.trim(): row.id,
    };
    final holdingIdByClientId = {
      for (final row in await select(holdings).get())
        if ((row.clientId ?? '').trim().isNotEmpty)
          row.clientId!.trim(): row.id,
    };
    final cashAccountIdByClientId = {
      for (final row in await select(cashAccounts).get())
        if ((row.clientId ?? '').trim().isNotEmpty)
          row.clientId!.trim(): row.id,
    };

    int snapshotAssetId(Map<String, dynamic> row) {
      final assetClientId = _nullableString(row['asset_client_id']);
      if (assetClientId != null) {
        return assetIdByClientId[assetClientId] ?? -1;
      }
      return _readInt(row['asset_id']);
    }

    int? snapshotNullableAssetId(Map<String, dynamic> row) {
      final assetClientId = _nullableString(row['asset_client_id']);
      if (assetClientId != null) {
        return assetIdByClientId[assetClientId];
      }
      return _readNullableInt(row['asset_id']);
    }

    int? snapshotHoldingId(Map<String, dynamic> row) {
      final holdingClientId = _nullableString(row['holding_client_id']);
      if (holdingClientId != null) {
        return holdingIdByClientId[holdingClientId];
      }
      return _readNullableInt(row['holding_id']);
    }

    int? snapshotCashAccountId(Map<String, dynamic> row) {
      final cashAccountClientId = _nullableString(
        row['cash_account_client_id'],
      );
      if (cashAccountClientId != null) {
        return cashAccountIdByClientId[cashAccountClientId];
      }
      return _readNullableInt(row['cash_account_id']);
    }

    var importedCount = 0;
    await transaction(() async {
      if ((ownerId != null && await localDataOwner() != ownerId) ||
          canApply?.call() == false) {
        throw StateError('Snapshot owner changed');
      }
      for (final date in removedDates) {
        await _deleteExistingSnapshotForDate(date);
        await customStatement(
          'DELETE FROM snapshot_notes WHERE snapshot_date = ? AND dirty = 0',
          [date],
        );
      }
      for (final snapshot in snapshots) {
        final snapshotDate = _normalizeSnapshotDateKey(
          _readString(snapshot['snapshot_date']),
        );
        if (snapshotDate.isEmpty) {
          continue;
        }

        await _deleteExistingSnapshotForDate(snapshotDate);

        final snapshotId = await into(dailyPortfolioSnapshots).insert(
          DailyPortfolioSnapshotsCompanion.insert(
            snapshotDate: snapshotDate,
            totalPurchaseAmount: _readDouble(snapshot['total_purchase_amount']),
            totalValuationAmount: _readDouble(
              snapshot['total_valuation_amount'],
            ),
            profitAmount: _readDouble(snapshot['profit_amount']),
            profitRate: _readDouble(snapshot['profit_rate']),
            exchangeRate: Value(_readDouble(snapshot['exchange_rate'], 1.0)),
            createdAt: _readString(
              snapshot['created_at'],
              fallback: DateTime.now().toIso8601String(),
            ),
          ),
        );

        final itemRows = _readMapList(snapshot['items']);
        final holdingRows = _readMapList(snapshot['holding_items']);
        final cashAccountRows = _readMapList(snapshot['cash_accounts']);

        await batch((batch) {
          for (final item in itemRows) {
            final assetTitle = _readString(item['asset_title']);
            if (assetTitle.isEmpty) {
              continue;
            }
            batch.insert(
              dailyPortfolioSnapshotItems,
              DailyPortfolioSnapshotItemsCompanion.insert(
                snapshotId: snapshotId,
                assetId: snapshotAssetId(item),
                assetClientId: Value(_nullableString(item['asset_client_id'])),
                assetTitle: assetTitle,
                totalPurchaseAmount: _readDouble(item['total_purchase_amount']),
                totalValuationAmount: _readDouble(
                  item['total_valuation_amount'],
                ),
                profitAmount: _readDouble(item['profit_amount']),
                profitRate: _readDouble(item['profit_rate']),
                holdingCount: _readInt(item['holding_count'], fallback: 0),
              ),
            );
          }

          for (final holding in holdingRows) {
            final assetTitle = _readString(holding['asset_title']);
            final holdingName = _readString(holding['holding_name']);
            if (assetTitle.isEmpty || holdingName.isEmpty) {
              continue;
            }
            batch.insert(
              dailyPortfolioSnapshotHoldingItems,
              DailyPortfolioSnapshotHoldingItemsCompanion.insert(
                snapshotId: snapshotId,
                assetTitle: assetTitle,
                holdingName: holdingName,
                holdingSymbol: _readString(holding['holding_symbol']),
                currencyCode: _readString(
                  holding['currency_code'],
                  fallback: 'KRW',
                ),
                quantity: _readDouble(holding['quantity']),
                totalPurchaseAmount: _readDouble(
                  holding['total_purchase_amount'],
                ),
                totalValuationAmount: _readDouble(
                  holding['total_valuation_amount'],
                ),
                profitAmount: _readDouble(holding['profit_amount']),
                profitRate: _readDouble(holding['profit_rate']),
                assetId: Value.absentIfNull(snapshotNullableAssetId(holding)),
                assetClientId: Value.absentIfNull(
                  _nullableString(holding['asset_client_id']),
                ),
                holdingId: Value.absentIfNull(snapshotHoldingId(holding)),
                holdingClientId: Value.absentIfNull(
                  _nullableString(holding['holding_client_id']),
                ),
              ),
            );
          }

          for (final account in cashAccountRows) {
            final assetTitle = _readString(account['asset_title']);
            final cashAccountName = _readString(account['cash_account_name']);
            if (assetTitle.isEmpty || cashAccountName.isEmpty) {
              continue;
            }
            batch.customStatement(
              'INSERT INTO daily_portfolio_snapshot_cash_accounts '
              '(snapshot_id, asset_id, asset_client_id, asset_title, cash_account_id, '
              'cash_account_client_id, cash_account_name, currency_code, balance, note) '
              'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
              [
                snapshotId,
                snapshotNullableAssetId(account),
                _nullableString(account['asset_client_id']),
                assetTitle,
                snapshotCashAccountId(account),
                _nullableString(account['cash_account_client_id']),
                cashAccountName,
                _readString(account['currency_code'], fallback: 'KRW'),
                _readDouble(account['balance']),
                _readString(account['note']),
              ],
            );
          }
        });

        await customStatement(
          'INSERT INTO snapshot_notes (snapshot_date, note, dirty, last_modified_at) '
          'VALUES (?, ?, 0, ?) ON CONFLICT(snapshot_date) DO UPDATE SET '
          'note = excluded.note, last_modified_at = excluded.last_modified_at '
          'WHERE snapshot_notes.dirty = 0',
          [snapshotDate, _readString(snapshot['note']), _syncTimestamp()],
        );
        if (snapshot['sync_revision'] != null) {
          await customStatement(
            'UPDATE daily_portfolio_snapshots SET sync_revision = ? WHERE id = ?',
            [snapshot['sync_revision'], snapshotId],
          );
        }
        importedCount++;
      }
      if (canApply?.call() == false) throw StateError('Snapshot owner changed');
    });

    return importedCount;
  }

  Future<void> backfillAllSnapshotDetails() async {
    // Snapshot backfill is handled by server-delivered payloads.
  }

  Future<void> insertManualPortfolioSnapshot({
    required String snapshotDate,
    required Map<String, double> assetValues,
  }) async {
    // Snapshots are no longer generated on-device.
  }

  Future<void> ensureSeededHistoricalSnapshots() async {
    // Historical snapshots are delivered by the server.
  }

  Future<void> deletePortfolioSnapshotItem({
    required int snapshotItemId,
    required int snapshotId,
    int? assetId,
    required String assetTitle,
  }) async {
    await transaction(() async {
      final holdingDelete = delete(dailyPortfolioSnapshotHoldingItems)
        ..where((table) => table.snapshotId.equals(snapshotId));
      if (assetId != null) {
        holdingDelete.where((table) => table.assetId.equals(assetId));
      } else {
        holdingDelete.where((table) => table.assetTitle.equals(assetTitle));
      }
      await holdingDelete.go();

      if (assetId != null) {
        await customStatement(
          'DELETE FROM daily_portfolio_snapshot_cash_accounts '
          'WHERE snapshot_id = ? AND asset_id = ?',
          [snapshotId, assetId],
        );
      } else {
        await customStatement(
          'DELETE FROM daily_portfolio_snapshot_cash_accounts '
          'WHERE snapshot_id = ? AND asset_title = ?',
          [snapshotId, assetTitle],
        );
      }

      await (delete(
        dailyPortfolioSnapshotItems,
      )..where((table) => table.id.equals(snapshotItemId))).go();
    });
  }

  Future<void> deletePortfolioSnapshotHoldingItem(
    int snapshotHoldingItemId,
  ) async {
    await (delete(
      dailyPortfolioSnapshotHoldingItems,
    )..where((table) => table.id.equals(snapshotHoldingItemId))).go();
  }

  Future<DailyPortfolioSnapshot?> fetchPortfolioSnapshotByDate(
    String snapshotDate,
  ) {
    return (select(dailyPortfolioSnapshots)
          ..where((table) => table.snapshotDate.equals(snapshotDate))
          ..limit(1))
        .getSingleOrNull();
  }

  Future<DailyPortfolioSnapshot?> fetchPreviousPortfolioSnapshot(
    String snapshotDate,
  ) {
    return (select(dailyPortfolioSnapshots)
          ..where(
            (table) => table.snapshotDate.isSmallerThanValue(snapshotDate),
          )
          ..orderBy([(table) => OrderingTerm.desc(table.snapshotDate)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<DailyPortfolioSnapshot?> fetchNextPortfolioSnapshot(
    String snapshotDate,
  ) {
    return (select(dailyPortfolioSnapshots)
          ..where((table) => table.snapshotDate.isBiggerThanValue(snapshotDate))
          ..orderBy([(table) => OrderingTerm.asc(table.snapshotDate)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<List<DailyPortfolioSnapshot>> fetchRecentPortfolioSnapshots({
    int maxDates = 6,
  }) async {
    final rows =
        await (select(dailyPortfolioSnapshots)
              ..orderBy([(table) => OrderingTerm.desc(table.snapshotDate)])
              ..limit(maxDates))
            .get();

    return rows..sort((a, b) => a.snapshotDate.compareTo(b.snapshotDate));
  }

  Future<List<DailyPortfolioSnapshot>> fetchAllPortfolioSnapshots({
    String? from,
    String? to,
  }) {
    final query = select(dailyPortfolioSnapshots)
      ..orderBy([(table) => OrderingTerm.asc(table.snapshotDate)]);
    if (from != null) {
      query.where((table) => table.snapshotDate.isBiggerOrEqualValue(from));
    }
    if (to != null) {
      query.where((table) => table.snapshotDate.isSmallerOrEqualValue(to));
    }
    return query.get();
  }

  Future<List<PortfolioDailyReturn>> fetchPortfolioDailyReturns({
    String localUserId = 'local',
    String? from,
    String? to,
  }) {
    final query = select(portfolioDailyReturns)
      ..where((table) => table.localUserId.equals(localUserId));
    final normalizedFrom = from == null
        ? null
        : _normalizeSnapshotDateKey(from);
    final normalizedTo = to == null ? null : _normalizeSnapshotDateKey(to);
    if (normalizedFrom != null) {
      query.where(
        (table) => table.returnDate.isBiggerOrEqualValue(normalizedFrom),
      );
    }
    if (normalizedTo != null) {
      query.where(
        (table) => table.returnDate.isSmallerOrEqualValue(normalizedTo),
      );
    }
    query.orderBy([(table) => OrderingTerm.asc(table.returnDate)]);
    return query.get();
  }

  Future<void> saveBenchmarkPrice({
    required String benchmarkCode,
    required String priceDate,
    required double closePrice,
    double? adjustedClosePrice,
    String currencyCode = 'KRW',
    double? fxRateToKrw,
    String? source,
  }) async {
    await _ensureBenchmarkPricesTable();
    final now = _syncTimestamp();
    await into(benchmarkPrices).insert(
      BenchmarkPricesCompanion.insert(
        benchmarkCode: benchmarkCode,
        priceDate: _normalizeSnapshotDateKey(priceDate),
        closePrice: closePrice,
        adjustedClosePrice: Value(adjustedClosePrice),
        currencyCode: Value(currencyCode),
        fxRateToKrw: Value(fxRateToKrw),
        source: Value(source),
        createdAt: now,
        updatedAt: now,
      ),
      mode: InsertMode.insertOrReplace,
    );
  }

  Future<List<BenchmarkPrice>> fetchBenchmarkPrices({
    required String benchmarkCode,
    String? from,
    String? to,
  }) {
    final query = select(benchmarkPrices)
      ..where((table) => table.benchmarkCode.equals(benchmarkCode));
    final normalizedFrom = from == null
        ? null
        : _normalizeSnapshotDateKey(from);
    final normalizedTo = to == null ? null : _normalizeSnapshotDateKey(to);
    if (normalizedFrom != null) {
      query.where(
        (table) => table.priceDate.isBiggerOrEqualValue(normalizedFrom),
      );
    }
    if (normalizedTo != null) {
      query.where(
        (table) => table.priceDate.isSmallerOrEqualValue(normalizedTo),
      );
    }
    query.orderBy([(table) => OrderingTerm.asc(table.priceDate)]);
    return query.get();
  }

  Future<BenchmarkPeriodComparisonResult?> compareBenchmarkPeriodReturn({
    required String benchmarkCode,
    required String from,
    required String to,
    required double portfolioCumulativeReturn,
  }) async {
    final benchmarkRows = await fetchBenchmarkPrices(
      benchmarkCode: benchmarkCode,
      from: from,
      to: to,
    );
    final boundary = _benchmarkPeriodBoundary(benchmarkRows);
    if (boundary == null ||
        boundary.start.priceDate != from ||
        boundary.end.priceDate != to) {
      return null;
    }

    final startValue = _benchmarkEffectiveKrwValue(boundary.start);
    final endValue = _benchmarkEffectiveKrwValue(boundary.end);
    if (startValue == null ||
        endValue == null ||
        startValue.abs() <= performanceCalculationTolerance) {
      return null;
    }

    final benchmarkPeriodReturn = endValue / startValue - 1;
    return BenchmarkPeriodComparisonResult(
      benchmarkCode: benchmarkCode,
      portfolioCumulativeReturn: portfolioCumulativeReturn,
      benchmarkPeriodReturn: benchmarkPeriodReturn,
      excessReturn: portfolioCumulativeReturn - benchmarkPeriodReturn,
      benchmarkStartDate: boundary.start.priceDate,
      benchmarkEndDate: boundary.end.priceDate,
      benchmarkStartValue: startValue,
      benchmarkEndValue: endValue,
    );
  }

  Future<BenchmarkComparisonResult?> compareBenchmarkToPortfolioReturns({
    required String benchmarkCode,
    String localUserId = 'local',
    String? from,
    String? to,
    int minimumCommonObservations = 20,
  }) async {
    if (minimumCommonObservations <= 0) return null;

    final portfolioRows = await fetchPortfolioDailyReturns(
      localUserId: localUserId,
      from: from,
      to: to,
    );
    final benchmarkRows = await fetchBenchmarkPrices(
      benchmarkCode: benchmarkCode,
      from: from,
      to: to,
    );
    final benchmarkReturnByDate = _benchmarkDailyReturnByDate(benchmarkRows);
    final portfolioReturns = <double>[];
    final benchmarkReturns = <double>[];

    for (final portfolioRow in portfolioRows) {
      final portfolioReturn = portfolioRow.dailyReturn;
      final benchmarkReturn = benchmarkReturnByDate[portfolioRow.returnDate];
      if (portfolioReturn == null || benchmarkReturn == null) continue;
      portfolioReturns.add(portfolioReturn);
      benchmarkReturns.add(benchmarkReturn);
    }

    if (portfolioReturns.length < minimumCommonObservations) return null;

    final portfolioCumulativeReturn = calculateCumulativeReturn(
      portfolioReturns,
    );
    final benchmarkCumulativeReturn = calculateCumulativeReturn(
      benchmarkReturns,
    );
    if (portfolioCumulativeReturn == null ||
        benchmarkCumulativeReturn == null) {
      return null;
    }

    return BenchmarkComparisonResult(
      benchmarkCode: benchmarkCode,
      commonObservationCount: portfolioReturns.length,
      portfolioCumulativeReturn: portfolioCumulativeReturn,
      benchmarkCumulativeReturn: benchmarkCumulativeReturn,
      excessReturn: portfolioCumulativeReturn - benchmarkCumulativeReturn,
    );
  }

  Map<String, double> _benchmarkDailyReturnByDate(List<BenchmarkPrice> prices) {
    final result = <String, double>{};
    double? previousValue;
    for (final price in prices) {
      final effectiveValue = _benchmarkEffectiveKrwValue(price);
      if (effectiveValue == null) {
        previousValue = null;
        continue;
      }
      if (previousValue != null &&
          previousValue.abs() > performanceCalculationTolerance) {
        result[price.priceDate] = effectiveValue / previousValue - 1;
      }
      previousValue = effectiveValue;
    }
    return result;
  }

  _BenchmarkBoundary? _benchmarkPeriodBoundary(List<BenchmarkPrice> prices) {
    final usablePrices = prices
        .where((price) => _benchmarkEffectiveKrwValue(price) != null)
        .toList(growable: false);
    if (usablePrices.isEmpty) return null;
    usablePrices.sort((a, b) => a.priceDate.compareTo(b.priceDate));
    final start = usablePrices.first;
    final end = usablePrices.last;
    return _BenchmarkBoundary(start: start, end: end);
  }

  double? _benchmarkEffectiveKrwValue(BenchmarkPrice price) {
    final sourceValue =
        (price.adjustedClosePrice != null && price.adjustedClosePrice! > 0)
        ? price.adjustedClosePrice!
        : price.closePrice;
    if (sourceValue <= 0) return null;
    final currencyCode = price.currencyCode.trim().toUpperCase();
    if (currencyCode == 'KRW' || currencyCode == 'POINTS') return sourceValue;
    final fxRate = price.fxRateToKrw;
    if (fxRate == null || fxRate <= 0) return null;
    return sourceValue * fxRate;
  }

  Future<int> rebuildPortfolioDailyReturns({
    String localUserId = 'local',
    String? from,
    String? to,
  }) async {
    await _ensurePortfolioDailyReturnsTable();
    final normalizedFrom = from == null
        ? null
        : _normalizeSnapshotDateKey(from);
    final normalizedTo = to == null ? null : _normalizeSnapshotDateKey(to);
    final now = _syncTimestamp();

    return transaction(() async {
      final returns = await calculatePortfolioDailyReturns(
        from: normalizedFrom,
        to: normalizedTo,
      );
      await _deletePortfolioDailyReturnsInRange(
        localUserId: localUserId,
        from: normalizedFrom,
        to: normalizedTo,
      );
      for (final row in returns) {
        await into(portfolioDailyReturns).insert(
          PortfolioDailyReturnsCompanion.insert(
            localUserId: localUserId,
            returnDate: row.date,
            beginningValueKrw: Value(row.beginningValue),
            endingValueKrw: row.endingValue,
            portfolioValueKrw: row.endingValue,
            externalCashFlowKrw: Value(row.externalCashFlow),
            dailyReturn: Value(row.dailyReturn),
            dataQuality: Value(row.dataQuality),
            calculationVersion: const Value(1),
            createdAt: now,
            updatedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
      return returns.length;
    });
  }

  Future<List<PortfolioReturnObservation>> calculatePortfolioDailyReturns({
    String? from,
    String? to,
  }) async {
    final baseline = from == null ? null : _previousDateKey(from);
    final snapshots = await fetchAllPortfolioSnapshots(from: baseline, to: to);
    final snapshotByDate = {
      for (final snapshot in snapshots)
        _normalizeSnapshotDateKey(snapshot.snapshotDate): snapshot,
    };
    final cashFlowByDate = await fetchExternalCashFlowKrwByDate(
      from: from,
      to: to,
    );
    final fallbackFxDates = await _fetchExternalCashFlowFallbackFxDates(
      from: from,
      to: to,
    );
    final returns = <PortfolioReturnObservation>[];
    for (final snapshot in snapshots) {
      final date = _normalizeSnapshotDateKey(snapshot.snapshotDate);
      if (from != null && date.compareTo(from) < 0) continue;
      final beginningValue =
          snapshotByDate[_previousDateKey(date)]?.totalValuationAmount;
      final endingValue = snapshot.totalValuationAmount;
      final externalCashFlow = cashFlowByDate[date] ?? 0;
      returns.add((
        date: date,
        beginningValue: beginningValue,
        endingValue: endingValue,
        externalCashFlow: externalCashFlow,
        dailyReturn: beginningValue == null
            ? null
            : calculateCashFlowAdjustedDailyReturn(
                beginningValue: beginningValue,
                endingValue: endingValue,
                externalCashFlow: externalCashFlow,
              ),
        dataQuality: beginningValue == null
            ? 'missing_snapshot'
            : fallbackFxDates.contains(date)
            ? 'missing_fx'
            : 'complete',
      ));
    }
    return returns;
  }

  Future<void> _deletePortfolioDailyReturnsInRange({
    required String localUserId,
    String? from,
    String? to,
  }) async {
    final query = delete(portfolioDailyReturns)
      ..where((table) => table.localUserId.equals(localUserId));
    if (from != null) {
      query.where((table) => table.returnDate.isBiggerOrEqualValue(from));
    }
    if (to != null) {
      query.where((table) => table.returnDate.isSmallerOrEqualValue(to));
    }
    await query.go();
  }

  Future<Map<String, double>> fetchExternalCashFlowKrwByDate({
    String? from,
    String? to,
    bool visibleOnly = false,
  }) async {
    final rows = await _fetchExternalCashFlowRows(
      from: from,
      to: to,
      visibleOnly: visibleOnly,
    );
    final result = <String, double>{};
    for (final row in rows) {
      final returnDate = row.returnDate;
      final cashFlowKrw = await _toKrwCashFlow(
        row.cashDelta,
        currencyCode: row.currencyCode,
        fxRate: row.fxRate,
        date: returnDate,
      );
      result[returnDate] = (result[returnDate] ?? 0) + cashFlowKrw;
    }
    return result;
  }

  /// Net capital crossing between visible and hidden positions within an event.
  Future<Map<String, double>> fetchVisibilityBoundaryFlows({
    DateTime? from,
    DateTime? to,
  }) async {
    final rows = await customSelect(
      '''
      WITH legs AS (
        SELECT tl.event_id, REPLACE(SUBSTR(te.occurred_at, 1, 10), '.', '-') AS day,
          tl.currency_code, tl.fx_rate,
          CASE WHEN 1 = 1 ${_visibleLedgerLineWhereClause()} THEN 1 ELSE 0 END AS visible,
          CASE tl.action
            WHEN 'buy' THEN ABS(tl.gross_amount)
            WHEN 'sell' THEN -ABS(tl.gross_amount)
            WHEN 'dividend' THEN -ABS(tl.gross_amount)
            WHEN 'interest' THEN -ABS(tl.gross_amount)
            ELSE tl.cash_delta
          END AS amount
        FROM transaction_lines tl JOIN transaction_events te ON te.id = tl.event_id
        LEFT JOIN holdings h ON h.id = tl.holding_id
        LEFT JOIN cash_accounts ca ON ca.id = tl.cash_account_id
        LEFT JOIN assets a ON a.id = COALESCE(tl.asset_id, h.asset_id, ca.asset_id)
        WHERE tl.deleted_at IS NULL AND te.deleted_at IS NULL
          AND te.source NOT IN ('snapshot_restore', 'history_display', 'record_only')
          AND tl.action IN ('transfer_in','transfer_out','fx_in','fx_out',
                            'buy','sell','dividend','interest','settlement')
          ${_ledgerDateWhereClause(from: from, to: to)}
      )
      SELECT day, currency_code, fx_rate, amount FROM legs WHERE visible = 1
        AND event_id IN (SELECT event_id FROM legs WHERE visible = 0)
      ''',
      variables: _ledgerDateVariables(from: from, to: to),
      readsFrom: {
        transactionLines,
        transactionEvents,
        holdings,
        cashAccounts,
        assets,
      },
    ).get();
    final result = <String, double>{};
    for (final row in rows) {
      final day = row.read<String>('day');
      final amount = await _toKrwCashFlow(
        row.read<double>('amount'),
        currencyCode: row.read<String>('currency_code'),
        fxRate: row.readNullable<double>('fx_rate'),
        date: day,
      );
      result[day] = (result[day] ?? 0) + amount;
    }
    return result;
  }

  Future<Set<String>> _fetchExternalCashFlowFallbackFxDates({
    String? from,
    String? to,
  }) async {
    final rows = await _fetchExternalCashFlowRows(from: from, to: to);
    final result = <String>{};
    for (final row in rows) {
      if (row.currencyCode == 'KRW' || (row.fxRate ?? 0) > 0) continue;
      result.add(row.returnDate);
    }
    return result;
  }

  Future<List<_ExternalCashFlowRow>> _fetchExternalCashFlowRows({
    String? from,
    String? to,
    bool visibleOnly = false,
  }) async {
    final whereClauses = <String>[
      'te.deleted_at IS NULL',
      'tl.deleted_at IS NULL',
      "te.source NOT IN ('snapshot_restore', 'history_display', 'record_only')",
      "te.flow_category IN ('external_deposit', 'external_withdrawal')",
      "tl.action IN ('deposit', 'withdrawal')",
    ];
    final variables = <Variable<Object>>[];
    if (from != null) {
      whereClauses.add("REPLACE(SUBSTR(te.occurred_at, 1, 10), '.', '-') >= ?");
      variables.add(Variable.withString(from));
    }
    if (to != null) {
      whereClauses.add("REPLACE(SUBSTR(te.occurred_at, 1, 10), '.', '-') <= ?");
      variables.add(Variable.withString(to));
    }

    final rows = await customSelect(
      '''
        SELECT
          REPLACE(SUBSTR(te.occurred_at, 1, 10), '.', '-') AS return_date,
          COALESCE(tl.currency_code, 'KRW') AS currency_code,
          tl.fx_rate AS fx_rate,
          COALESCE(tl.cash_delta, 0) AS cash_delta
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        LEFT JOIN cash_accounts ca ON ca.id = tl.cash_account_id
        LEFT JOIN assets a ON a.id = COALESCE(tl.asset_id, ca.asset_id)
        WHERE ${whereClauses.join(' AND ')}
          ${visibleOnly ? 'AND COALESCE(a.hidden, 0) = 0 AND COALESCE(ca.hidden, 0) = 0 AND a.deleted_at IS NULL AND ca.deleted_at IS NULL' : ''}
      ''',
      variables: variables,
      readsFrom: {transactionEvents, transactionLines},
    ).get();

    return rows
        .map(
          (row) => _ExternalCashFlowRow(
            returnDate: row.read<String>('return_date'),
            currencyCode: row.read<String>('currency_code'),
            fxRate: row.readNullable<double>('fx_rate'),
            cashDelta: row.read<double>('cash_delta'),
          ),
        )
        .toList(growable: false);
  }

  Future<double> _toKrwCashFlow(
    double amount, {
    required String currencyCode,
    required double? fxRate,
    required String date,
  }) async {
    if (currencyCode == 'KRW') return amount;
    final resolvedFxRate = (fxRate != null && fxRate > 0)
        ? fxRate
        : await _fetchExchangeRateOnOrBefore(date) ??
              await fetchLatestExchangeRate() ??
              1.0;
    return amount * resolvedFxRate;
  }

  Future<double?> _fetchExchangeRateOnOrBefore(
    String date, {
    String currencyPair = 'USD/KRW',
  }) async {
    final normalizedDate = _normalizeSnapshotDateKey(date);
    final row = await customSelect(
      '''
        SELECT rate
        FROM exchange_rates
        WHERE currency_pair = ?
          AND REPLACE(SUBSTR(recorded_at, 1, 10), '.', '-') <= ?
        ORDER BY recorded_at DESC
        LIMIT 1
      ''',
      variables: [
        Variable.withString(currencyPair),
        Variable.withString(normalizedDate),
      ],
      readsFrom: {exchangeRates},
    ).getSingleOrNull();
    return row?.read<double>('rate');
  }

  String? _previousDateKey(String date) {
    final normalizedDate = _normalizeSnapshotDateKey(date);
    final parsed = DateTime.tryParse(normalizedDate);
    if (parsed == null) return null;
    final previousDate = parsed.subtract(const Duration(days: 1));
    return _dateKey(previousDate);
  }

  String _dateKey(DateTime date) {
    final normalized = DateTime(date.year, date.month, date.day);
    final year = normalized.year.toString().padLeft(4, '0');
    final month = normalized.month.toString().padLeft(2, '0');
    final day = normalized.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  Future<List<DailyPortfolioSnapshotItem>> fetchPortfolioSnapshotItemsByDates(
    List<String> snapshotDates,
  ) async {
    if (snapshotDates.isEmpty) return const [];

    final snapshots = await (select(
      dailyPortfolioSnapshots,
    )..where((table) => table.snapshotDate.isIn(snapshotDates))).get();
    if (snapshots.isEmpty) return const [];

    final snapshotIdByDate = {
      for (final snapshot in snapshots) snapshot.id: snapshot.snapshotDate,
    };
    final rows =
        await (select(dailyPortfolioSnapshotItems)
              ..where(
                (table) =>
                    table.snapshotId.isIn(snapshotIdByDate.keys.toList()),
              )
              ..orderBy([
                (table) => OrderingTerm.asc(table.snapshotId),
                (table) => OrderingTerm.asc(table.assetTitle),
              ]))
            .get();

    rows.sort((a, b) {
      final dateA = snapshotIdByDate[a.snapshotId] ?? '';
      final dateB = snapshotIdByDate[b.snapshotId] ?? '';
      final dateCompare = dateA.compareTo(dateB);
      if (dateCompare != 0) return dateCompare;
      return a.assetTitle.compareTo(b.assetTitle);
    });

    return rows;
  }

  Future<List<DailyPortfolioSnapshotHoldingItem>>
  fetchPortfolioSnapshotHoldingItemsByDates(List<String> snapshotDates) async {
    if (snapshotDates.isEmpty) return const [];

    final snapshots = await (select(
      dailyPortfolioSnapshots,
    )..where((table) => table.snapshotDate.isIn(snapshotDates))).get();
    if (snapshots.isEmpty) return const [];

    final snapshotIdByDate = {
      for (final snapshot in snapshots) snapshot.id: snapshot.snapshotDate,
    };
    final rows =
        await (select(dailyPortfolioSnapshotHoldingItems)
              ..where(
                (table) =>
                    table.snapshotId.isIn(snapshotIdByDate.keys.toList()),
              )
              ..orderBy([
                (table) => OrderingTerm.asc(table.snapshotId),
                (table) => OrderingTerm.asc(table.assetTitle),
                (table) => OrderingTerm.asc(table.holdingName),
              ]))
            .get();

    rows.sort((a, b) {
      final dateA = snapshotIdByDate[a.snapshotId] ?? '';
      final dateB = snapshotIdByDate[b.snapshotId] ?? '';
      final dateCompare = dateA.compareTo(dateB);
      if (dateCompare != 0) return dateCompare;
      final assetCompare = a.assetTitle.compareTo(b.assetTitle);
      if (assetCompare != 0) return assetCompare;
      return a.holdingName.compareTo(b.holdingName);
    });

    return rows;
  }

  Future<void> _deleteExistingSnapshotForDate(String snapshotDate) async {
    final normalizedDate = _normalizeSnapshotDateKey(snapshotDate);
    if (normalizedDate.isEmpty) return;

    final existingSnapshotRows = await customSelect(
      'SELECT * FROM daily_portfolio_snapshots WHERE substr(snapshot_date, 1, 10) = ?',
      variables: [Variable<String>(normalizedDate)],
      readsFrom: {dailyPortfolioSnapshots},
    ).get();
    final existingSnapshotIds = existingSnapshotRows
        .map((row) => row.read<int>('id'))
        .whereType<int>()
        .toList(growable: false);
    if (existingSnapshotIds.isEmpty) return;

    final placeholders = List.filled(
      existingSnapshotIds.length,
      '?',
    ).join(', ');
    await customStatement(
      'DELETE FROM daily_portfolio_snapshot_cash_accounts '
      'WHERE snapshot_id IN ($placeholders)',
      existingSnapshotIds,
    );
    await (delete(
      dailyPortfolioSnapshotHoldingItems,
    )..where((table) => table.snapshotId.isIn(existingSnapshotIds))).go();
    await (delete(
      dailyPortfolioSnapshotItems,
    )..where((table) => table.snapshotId.isIn(existingSnapshotIds))).go();
    await (delete(
      dailyPortfolioSnapshots,
    )..where((table) => table.id.isIn(existingSnapshotIds))).go();
  }

  Future<void> _insertSnapshotCashAccountRows({
    required int snapshotId,
    required String snapshotDate,
  }) async {
    final assetRows = await (select(
      assets,
    )..orderBy([(table) => OrderingTerm.asc(table.sortOrder)])).get();
    final cashAccountRows =
        await (select(cashAccounts)..orderBy([
              (table) => OrderingTerm.asc(table.sortOrder),
              (table) => OrderingTerm.asc(table.id),
            ]))
            .get();

    final assetRowById = {for (final row in assetRows) row.id: row};

    await batch((batch) {
      for (final account in cashAccountRows) {
        final asset = assetRowById[account.assetId];
        if (asset == null) continue;
        batch.customStatement(
          'INSERT INTO daily_portfolio_snapshot_cash_accounts '
          '(snapshot_id, asset_id, asset_client_id, asset_title, cash_account_id, '
          'cash_account_client_id, cash_account_name, currency_code, balance, note) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            snapshotId,
            account.assetId,
            asset.clientId,
            asset.alias.isEmpty ? asset.title : asset.alias,
            account.id,
            account.clientId,
            account.name,
            account.currencyCode,
            account.balance,
            account.note,
          ],
        );
      }
    });
  }

  String _normalizeSnapshotDateKey(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '';
    final parsed = DateTime.tryParse(trimmed);
    if (parsed != null) {
      final month = parsed.month.toString().padLeft(2, '0');
      final day = parsed.day.toString().padLeft(2, '0');
      return '${parsed.year}-$month-$day';
    }
    return trimmed.split('T').first;
  }

  Future<void> _backfillExistingSnapshotCashAccounts() async {
    final snapshots = await (select(
      dailyPortfolioSnapshots,
    )..orderBy([(table) => OrderingTerm.asc(table.snapshotDate)])).get();
    for (final snapshot in snapshots) {
      await customStatement(
        'DELETE FROM daily_portfolio_snapshot_cash_accounts WHERE snapshot_id = ?',
        [snapshot.id],
      );
      await _insertSnapshotCashAccountRows(
        snapshotId: snapshot.id,
        snapshotDate: snapshot.snapshotDate,
      );
    }
  }

  Future<List<SnapshotCashAccountRecord>>
  fetchPortfolioSnapshotCashAccountsByDates(List<String> snapshotDates) async {
    if (snapshotDates.isEmpty) return const [];

    final snapshots = await (select(
      dailyPortfolioSnapshots,
    )..where((table) => table.snapshotDate.isIn(snapshotDates))).get();
    if (snapshots.isEmpty) return const [];

    final snapshotIdByDate = {
      for (final snapshot in snapshots) snapshot.id: snapshot.snapshotDate,
    };
    final placeholders = List.filled(snapshotIdByDate.length, '?').join(', ');
    final rows = await customSelect(
      'SELECT id, snapshot_id, asset_id, asset_client_id, asset_title, '
      'cash_account_id, cash_account_client_id, cash_account_name, '
      'currency_code, balance, note '
      'FROM daily_portfolio_snapshot_cash_accounts '
      'WHERE snapshot_id IN ($placeholders) '
      'ORDER BY snapshot_id ASC, asset_title ASC, cash_account_name ASC',
      variables: snapshotIdByDate.keys.map(Variable.withInt).toList(),
    ).get();

    rows.sort((a, b) {
      final dateA = snapshotIdByDate[a.read<int>('snapshot_id')] ?? '';
      final dateB = snapshotIdByDate[b.read<int>('snapshot_id')] ?? '';
      final dateCompare = dateA.compareTo(dateB);
      if (dateCompare != 0) return dateCompare;
      final assetCompare = a
          .read<String>('asset_title')
          .compareTo(b.read<String>('asset_title'));
      if (assetCompare != 0) return assetCompare;
      return a
          .read<String>('cash_account_name')
          .compareTo(b.read<String>('cash_account_name'));
    });

    return rows
        .map(
          (row) => SnapshotCashAccountRecord(
            id: row.read<int>('id'),
            snapshotId: row.read<int>('snapshot_id'),
            assetId: row.read<int?>('asset_id'),
            assetClientId: row.read<String?>('asset_client_id'),
            assetTitle: row.read<String>('asset_title'),
            cashAccountId: row.read<int?>('cash_account_id'),
            cashAccountClientId: row.read<String?>('cash_account_client_id'),
            cashAccountName: row.read<String>('cash_account_name'),
            currencyCode: row.read<String>('currency_code'),
            balance: row.read<double>('balance'),
            note: row.read<String>('note'),
          ),
        )
        .toList(growable: false);
  }

  Future<List<SnapshotTransactionRecord>> fetchTransactionsForDate(
    String snapshotDate,
  ) async {
    final rows = await customSelect(
      '''
        SELECT
          tl.id AS id,
          te.id AS event_id,
          te.legacy_source_id AS legacy_source_id,
          COALESCE(tl.asset_id, h.asset_id) AS asset_id,
          CASE WHEN a.alias IS NULL OR a.alias = '' THEN a.title ELSE a.alias END AS asset_title,
          tl.holding_id AS holding_id,
          COALESCE(h.name, '') AS holding_name,
          te.occurred_at AS date,
          tl.action AS action,
          te.title AS name,
          tl.unit_price AS unit_price,
          tl.gross_amount AS gross_amount,
          ABS(tl.quantity_delta) AS quantity,
          te.sort_order AS event_sort_order,
          tl.sort_order AS line_sort_order
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        LEFT JOIN holdings h ON h.id = tl.holding_id
        LEFT JOIN assets a ON a.id = COALESCE(tl.asset_id, h.asset_id)
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source != 'snapshot_restore'
          AND tl.holding_id IS NOT NULL
          AND tl.action IN (
            'opening_quantity',
            'buy',
            'sell',
            'dividend',
            'interest',
            'fee',
            'tax',
            'adjustment'
          )
        ORDER BY $_ledgerHistoryOrder
      ''',
      readsFrom: {transactionEvents, transactionLines, holdings, assets},
    ).get();

    return rows
        .where(
          (row) =>
              _normalizeStoredDateKey(row.read<String>('date')) == snapshotDate,
        )
        .map((row) {
          final assetId = row.read<int?>('asset_id');
          final action = row.read<String>('action');
          return SnapshotTransactionRecord(
            id: row.read<int>('id'),
            snapshotId: 0,
            assetId: assetId,
            assetTitle: row.read<String?>('asset_title') ?? '',
            holdingId: row.read<int?>('holding_id'),
            holdingName: row.read<String>('holding_name'),
            transactionId:
                row.read<int?>('legacy_source_id') ?? row.read<int>('event_id'),
            date: row.read<String>('date'),
            type: _ledgerInvestmentActionLabel(action),
            name: row.read<String>('name'),
            amount: _formatPlainNumber(
              _ledgerInvestmentDisplayAmount(
                action: action,
                unitPrice: row.read<double>('unit_price'),
                grossAmount: row.read<double>('gross_amount'),
              ),
            ),
            quantity: formatPlainQuantity(row.read<double>('quantity')),
            sortOrder: row.read<int>('event_sort_order'),
          );
        })
        .whereType<SnapshotTransactionRecord>()
        .toList(growable: false);
  }

  Future<List<SnapshotCashTransactionRecord>> fetchCashTransactionsForDate(
    String snapshotDate,
  ) async {
    final rows = await customSelect(
      '''
        SELECT
          tl.id AS id,
          te.id AS event_id,
          te.kind AS ledger_kind,
          te.legacy_source_id AS legacy_source_id,
          COALESCE(tl.asset_id, ca.asset_id) AS asset_id,
          CASE WHEN a.alias IS NULL OR a.alias = '' THEN a.title ELSE a.alias END AS asset_title,
          tl.cash_account_id AS cash_account_id,
          ca.name AS cash_account_name,
          tl.currency_code AS currency_code,
          te.occurred_at AS date,
          tl.action AS action,
          te.title AS name,
          tl.cash_delta AS cash_delta,
          te.sort_order AS event_sort_order,
          tl.sort_order AS line_sort_order
        FROM transaction_lines tl
        INNER JOIN transaction_events te ON te.id = tl.event_id
        LEFT JOIN cash_accounts ca ON ca.id = tl.cash_account_id
        LEFT JOIN assets a ON a.id = COALESCE(tl.asset_id, ca.asset_id)
        WHERE tl.deleted_at IS NULL
          AND te.deleted_at IS NULL
          AND te.source != 'snapshot_restore'
          AND tl.cash_account_id IS NOT NULL
          AND tl.action IN (
            'opening_cash',
            'settlement',
            'deposit',
            'withdrawal',
            'transfer_out',
            'transfer_in',
            'fx_out',
            'fx_in',
            'dividend',
            'interest',
            'fee',
            'tax',
            'adjustment'
          )
        ORDER BY $_ledgerHistoryOrder
      ''',
      readsFrom: {transactionEvents, transactionLines, cashAccounts, assets},
    ).get();

    return rows
        .where(
          (row) =>
              _normalizeStoredDateKey(row.read<String>('date')) == snapshotDate,
        )
        .map((row) {
          final cashDelta = row.read<double>('cash_delta');
          return SnapshotCashTransactionRecord(
            id: row.read<int>('id'),
            snapshotId: 0,
            assetId: row.read<int?>('asset_id'),
            assetTitle: row.read<String?>('asset_title') ?? '',
            cashAccountId: row.read<int?>('cash_account_id'),
            cashAccountName: row.read<String?>('cash_account_name') ?? '',
            currencyCode: row.read<String>('currency_code'),
            transactionId:
                row.read<int?>('legacy_source_id') ?? row.read<int>('event_id'),
            linkedTransactionId: row.read<int>('event_id'),
            date: row.read<String>('date'),
            type:
                row.read<String>('ledger_kind') == 'income' &&
                    row.read<String>('action') == 'settlement'
                ? '수입 입금'
                : _ledgerCashActionLabel(
                    action: row.read<String>('action'),
                    cashDelta: cashDelta,
                  ),
            name: row.read<String>('name'),
            amount: _formatPlainNumber(cashDelta),
            sortOrder: row.read<int>('event_sort_order'),
          );
        })
        .whereType<SnapshotCashTransactionRecord>()
        .toList(growable: false);
  }

  Future<List<DailyPortfolioSnapshotHoldingItem>>
  fetchDisplayPortfolioSnapshotHoldingItemsByDates(
    List<String> snapshotDates,
  ) async {
    if (snapshotDates.isEmpty) return const [];

    final assets = await fetchAssets(includeClosed: true);
    final assetById = {
      for (final asset in assets)
        if (asset.id != null) asset.id!: asset,
    };
    final assetByTitle = {
      for (final asset in assets)
        _normalizeSnapshotLookupText(asset.displayName): asset,
    };
    final visibleAssets = assets
        .where((asset) => !asset.isHidden)
        .toList(growable: false);
    final visibleAssetIds = visibleAssets
        .map((asset) => asset.id)
        .whereType<int>()
        .toSet();
    final visibleHoldingIds = visibleAssets
        .expand((asset) => asset.visibleHoldings)
        .map((holding) => holding.id)
        .whereType<int>()
        .toSet();
    final visibleAssetTitles = visibleAssets
        .map((asset) => _normalizeSnapshotLookupText(asset.displayName))
        .where((title) => title.isNotEmpty)
        .toSet();
    final visibleHoldingKeys = visibleAssets
        .expand(
          (asset) => asset.visibleHoldings.map(
            (holding) =>
                '${_normalizeSnapshotLookupText(holding.name)}|${_normalizeSnapshotLookupText(holding.symbol)}',
          ),
        )
        .where((key) => key != '|')
        .toSet();
    final visibleHoldingNames = visibleAssets
        .expand(
          (asset) => asset.visibleHoldings.map(
            (holding) => _normalizeSnapshotLookupText(holding.name),
          ),
        )
        .where((name) => name.isNotEmpty)
        .toSet();

    final rows = await fetchPortfolioSnapshotHoldingItemsByDates(snapshotDates);
    return rows
        .where((row) {
          final assetId = row.assetId;
          final assetTitle = _normalizeSnapshotLookupText(row.assetTitle);
          final matchedAsset = assetId == null
              ? assetByTitle[assetTitle]
              : assetById[assetId] ?? assetByTitle[assetTitle];
          if (matchedAsset == null || matchedAsset.isClosed) {
            return true;
          }
          if (matchedAsset.isHidden) {
            return false;
          }
          final assetMatches =
              assetId != null && visibleAssetIds.contains(assetId) ||
              assetTitle.isNotEmpty && visibleAssetTitles.contains(assetTitle);
          if (!assetMatches) {
            return false;
          }
          final holdingId = row.holdingId;
          if (holdingId != null && visibleHoldingIds.contains(holdingId)) {
            return true;
          }
          final holdingKey =
              '${_normalizeSnapshotLookupText(row.holdingName)}|${_normalizeSnapshotLookupText(row.holdingSymbol)}';
          final holdingName = _normalizeSnapshotLookupText(row.holdingName);
          return holdingKey != '|' && visibleHoldingKeys.contains(holdingKey) ||
              holdingName.isNotEmpty &&
                  visibleHoldingNames.contains(holdingName);
        })
        .toList(growable: false);
  }

  Future<List<DailyPortfolioSnapshotItem>>
  fetchDisplayPortfolioSnapshotItemsByDates(List<String> snapshotDates) async {
    if (snapshotDates.isEmpty) return const [];

    final assets = await fetchAssets(includeClosed: true);
    final visibleAssets = assets
        .where((asset) => !asset.isHidden)
        .toList(growable: false);
    final visibleManualAssetIds = visibleAssets
        .where((asset) => asset.id != null && asset.holdings.isEmpty)
        .map((asset) => asset.id!)
        .toSet();
    final visibleAssetTitles = visibleAssets
        .map((asset) => _normalizeSnapshotLookupText(asset.displayName))
        .where((title) => title.isNotEmpty)
        .toSet();
    final assetById = {
      for (final asset in assets)
        if (asset.id != null) asset.id!: asset,
    };
    final assetByTitle = {
      for (final asset in assets)
        _normalizeSnapshotLookupText(asset.displayName): asset,
    };

    final snapshots = await (select(
      dailyPortfolioSnapshots,
    )..where((table) => table.snapshotDate.isIn(snapshotDates))).get();
    if (snapshots.isEmpty) return const [];

    final snapshotDateById = {
      for (final snapshot in snapshots) snapshot.id: snapshot.snapshotDate,
    };
    final assetRows = await fetchPortfolioSnapshotItemsByDates(snapshotDates);
    final holdingRows = await fetchPortfolioSnapshotHoldingItemsByDates(
      snapshotDates,
    );
    final groupedRows = <String, DailyPortfolioSnapshotItem>{};
    var syntheticId = -1;

    for (final holding in holdingRows) {
      final assetId = holding.assetId;
      final assetTitleKey = _normalizeSnapshotLookupText(holding.assetTitle);
      final matchedAsset = assetId == null
          ? assetByTitle[assetTitleKey]
          : assetById[assetId] ?? assetByTitle[assetTitleKey];
      if (matchedAsset?.isHidden == true && matchedAsset?.isClosed != true) {
        continue;
      }
      final asset = assetId == null ? null : assetById[assetId];
      final resolvedMatchedAsset = asset ?? assetByTitle[assetTitleKey];
      final assetTitle = matchedAsset?.displayName ?? holding.assetTitle;
      final resolvedAssetId = resolvedMatchedAsset?.id ?? assetId;

      final key = '${holding.snapshotId}:${resolvedAssetId ?? assetTitleKey}';
      final existing = groupedRows[key];
      final nextPurchase =
          (existing?.totalPurchaseAmount ?? 0) + holding.totalPurchaseAmount;
      final nextValuation =
          (existing?.totalValuationAmount ?? 0) + holding.totalValuationAmount;
      final nextProfit = nextValuation - nextPurchase;
      final nextHoldingCount = (existing?.holdingCount ?? 0) + 1;

      groupedRows[key] = DailyPortfolioSnapshotItem(
        id: existing?.id ?? syntheticId--,
        snapshotId: holding.snapshotId,
        assetId: resolvedAssetId ?? -1,
        assetClientId: resolvedMatchedAsset?.clientId ?? holding.assetClientId,
        assetTitle: assetTitle,
        totalPurchaseAmount: nextPurchase,
        totalValuationAmount: nextValuation,
        profitAmount: nextProfit,
        profitRate: nextPurchase == 0 ? 0 : (nextProfit / nextPurchase) * 100,
        holdingCount: nextHoldingCount,
      );
    }

    final results = <DailyPortfolioSnapshotItem>[];
    final representedAssetKeys = {
      for (final row in results) '${row.snapshotId}:${row.assetId}',
    };

    for (final row in assetRows) {
      final assetTitleKey = _normalizeSnapshotLookupText(row.assetTitle);
      final asset = assetById[row.assetId];
      final matchedAsset = asset ?? assetByTitle[assetTitleKey];
      if (matchedAsset?.isHidden == true && matchedAsset?.isClosed != true) {
        continue;
      }
      final resolvedAssetId = matchedAsset?.id ?? row.assetId;
      final representedKey = '${row.snapshotId}:$resolvedAssetId';
      final isVisibleManualAsset =
          visibleManualAssetIds.contains(row.assetId) ||
          assetTitleKey.isNotEmpty &&
              visibleAssetTitles.contains(assetTitleKey) &&
              (matchedAsset?.holdings.isEmpty ?? false);
      final isMissingFromDisplayedHoldings = !representedAssetKeys.contains(
        representedKey,
      );
      if (!isVisibleManualAsset && !isMissingFromDisplayedHoldings) continue;
      results.add(
        matchedAsset == null
            ? row
            : row.copyWith(
                assetId: resolvedAssetId,
                assetClientId: Value(
                  matchedAsset.clientId ?? row.assetClientId,
                ),
                assetTitle: matchedAsset.isClosed
                    ? row.assetTitle
                    : matchedAsset.displayName,
              ),
      );
      representedAssetKeys.add(representedKey);
    }

    for (final row in groupedRows.values) {
      final key = '${row.snapshotId}:${row.assetId}';
      if (representedAssetKeys.contains(key)) continue;
      results.add(row);
      representedAssetKeys.add(key);
    }

    final deduplicated = <String, DailyPortfolioSnapshotItem>{};
    for (final row in results) {
      final key = '${row.snapshotId}:${row.assetId}';
      final existing = deduplicated[key];
      if (existing == null) {
        deduplicated[key] = row;
        continue;
      }

      final existingTitle = existing.assetTitle.trim();
      final nextTitle = row.assetTitle.trim();
      if (existingTitle.isEmpty && nextTitle.isNotEmpty) {
        deduplicated[key] = row;
        continue;
      }
      if (existing.holdingCount < row.holdingCount) {
        deduplicated[key] = row;
      }
    }

    final finalResults = deduplicated.values
        .where((row) => row.assetTitle.trim().isNotEmpty)
        .toList(growable: false);

    finalResults.sort((a, b) {
      final dateA = snapshotDateById[a.snapshotId] ?? '';
      final dateB = snapshotDateById[b.snapshotId] ?? '';
      final dateCompare = dateA.compareTo(dateB);
      if (dateCompare != 0) return dateCompare;
      return a.assetTitle.compareTo(b.assetTitle);
    });

    return finalResults;
  }

  Future<String> fetchSnapshotNote(String snapshotDate) async {
    final result = await customSelect(
      'SELECT note FROM snapshot_notes WHERE snapshot_date = ? LIMIT 1',
      variables: [Variable.withString(snapshotDate)],
      readsFrom: {},
    ).getSingleOrNull();

    return result?.data['note'] as String? ?? '';
  }

  Future<void> saveSnapshotNote({
    required String snapshotDate,
    required String note,
    bool markDirty = true,
  }) async {
    final lastModifiedAt = _syncTimestamp();
    await customStatement(
      '''
      INSERT INTO snapshot_notes (snapshot_date, note, dirty, last_modified_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(snapshot_date) DO UPDATE SET
        note = excluded.note,
        dirty = excluded.dirty,
        last_modified_at = excluded.last_modified_at
      ''',
      [snapshotDate, note, markDirty ? 1 : 0, lastModifiedAt],
    );
  }

  int _readInt(dynamic value, {int fallback = 0}) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value) ?? fallback;
    }
    return fallback;
  }

  int? _readNullableInt(dynamic value) {
    if (value == null) {
      return null;
    }
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  String _normalizeSnapshotLookupText(String value) {
    return value.trim().toLowerCase();
  }

  double _readDouble(dynamic value, [double fallback = 0]) {
    if (value is double) {
      return value;
    }
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value) ?? fallback;
    }
    return fallback;
  }

  String _readString(dynamic value, {String fallback = ''}) {
    if (value == null) {
      return fallback;
    }
    if (value is String) {
      return value;
    }
    return value.toString();
  }

  List<Map<String, dynamic>> _readMapList(dynamic value) {
    if (value is! List) {
      return const [];
    }
    return value
        .whereType<Map>()
        .map((row) => row.map((key, rowValue) => MapEntry('$key', rowValue)))
        .toList(growable: false);
  }

  Future<({List<AssetItem> assets, Map<int, double> targetRatios})>
  fetchPortfolioAllocations() {
    // Core sync can replace local asset IDs between reads.
    return transaction(() async {
      final assets = await fetchAssets();
      final targetRatios = await fetchAssetAllocationTargets();
      return (assets: assets, targetRatios: targetRatios);
    });
  }

  Future<Map<int, double>> fetchAssetAllocationTargets() async {
    final rows = await select(assetAllocationTargets).get();
    return {for (final row in rows) row.assetId: row.targetRatio};
  }

  Future<Set<String>> fetchTransactionDates() async {
    final rows =
        await (selectOnly(transactionEvents)
              ..addColumns([transactionEvents.occurredAt])
              ..where(
                transactionEvents.deletedAt.isNull() &
                    transactionEvents.source.equals('snapshot_restore').not(),
              ))
            .get();

    return {
      ...rows
          .map((row) => row.read(transactionEvents.occurredAt))
          .whereType<String>()
          .where((value) => value.isNotEmpty)
          .map(_normalizeStoredDateKey),
    };
  }

  Future<void> _ensureCashTables() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS cash_accounts (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        asset_id INTEGER NOT NULL REFERENCES assets(id),
        client_id TEXT,
        dirty INTEGER NOT NULL DEFAULT 0,
        last_modified_at TEXT,
        hidden INTEGER NOT NULL DEFAULT 0,
        currency_code TEXT NOT NULL DEFAULT 'KRW',
        name TEXT NOT NULL,
        base_balance REAL NOT NULL DEFAULT 0,
        balance REAL NOT NULL DEFAULT 0,
        note TEXT NOT NULL DEFAULT '',
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
    if (!await _columnExists('cash_accounts', 'base_balance')) {
      await customStatement(
        "ALTER TABLE cash_accounts ADD COLUMN base_balance REAL NOT NULL DEFAULT 0",
      );
      await _backfillCashAccountBaseBalances();
    }
    if (!await _columnExists('cash_accounts', 'client_id')) {
      await customStatement(
        'ALTER TABLE cash_accounts ADD COLUMN client_id TEXT',
      );
    }
    if (!await _columnExists('cash_accounts', 'dirty')) {
      await customStatement(
        'ALTER TABLE cash_accounts ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!await _columnExists('cash_accounts', 'last_modified_at')) {
      await customStatement(
        'ALTER TABLE cash_accounts ADD COLUMN last_modified_at TEXT',
      );
    }
    await customStatement('''
      CREATE TABLE IF NOT EXISTS cash_transactions (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        asset_id INTEGER NOT NULL REFERENCES assets(id),
        cash_account_id INTEGER NOT NULL REFERENCES cash_accounts(id),
        client_id TEXT,
        dirty INTEGER NOT NULL DEFAULT 0,
        last_modified_at TEXT,
        linked_transaction_id INTEGER REFERENCES cash_transactions(id),
        date TEXT NOT NULL,
        type TEXT NOT NULL,
        name TEXT NOT NULL,
        amount TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
    if (!await _columnExists('cash_transactions', 'linked_transaction_id')) {
      await customStatement(
        'ALTER TABLE cash_transactions ADD COLUMN linked_transaction_id INTEGER',
      );
    }
    if (!await _columnExists('cash_transactions', 'client_id')) {
      await customStatement(
        'ALTER TABLE cash_transactions ADD COLUMN client_id TEXT',
      );
    }
    if (!await _columnExists('cash_transactions', 'dirty')) {
      await customStatement(
        'ALTER TABLE cash_transactions ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!await _columnExists('cash_transactions', 'last_modified_at')) {
      await customStatement(
        'ALTER TABLE cash_transactions ADD COLUMN last_modified_at TEXT',
      );
    }
    if (!await _columnExists('cash_accounts', 'deleted_at')) {
      await customStatement(
        'ALTER TABLE cash_accounts ADD COLUMN deleted_at TEXT',
      );
    }
    if (!await _columnExists('cash_transactions', 'deleted_at')) {
      await customStatement(
        'ALTER TABLE cash_transactions ADD COLUMN deleted_at TEXT',
      );
    }
  }

  Future<void> _ensureStockQuoteCache() => customStatement('''
    CREATE TABLE IF NOT EXISTS stock_quote_cache (
      identity TEXT PRIMARY KEY, received_at INTEGER NOT NULL, payload TEXT NOT NULL
    )
  ''');

  Future<Map<String, dynamic>?> readStockQuote(String identity) async {
    final row = await customSelect(
      'SELECT received_at, payload FROM stock_quote_cache WHERE identity = ?',
      variables: [Variable.withString(identity)],
    ).getSingleOrNull();
    if (row == null) return null;
    return {
      ...jsonDecode(row.read<String>('payload')) as Map<String, dynamic>,
      '_receivedAt': DateTime.fromMillisecondsSinceEpoch(row.read<int>('received_at')),
    };
  }

  Future<void> saveStockQuote(
    String identity,
    Map<String, dynamic> payload,
    DateTime receivedAt,
  ) => transaction(() async {
    await customStatement('''
      INSERT INTO stock_quote_cache (identity, received_at, payload) VALUES (?, ?, ?)
      ON CONFLICT(identity) DO UPDATE SET
        received_at = excluded.received_at, payload = excluded.payload
      WHERE excluded.received_at >= stock_quote_cache.received_at
    ''', [identity, receivedAt.millisecondsSinceEpoch, jsonEncode(payload)]);
    await customStatement('''
      DELETE FROM stock_quote_cache WHERE identity IN (
        SELECT identity FROM stock_quote_cache ORDER BY received_at DESC, identity LIMIT -1 OFFSET 128
      )
    ''');
  });

  Future<void> clearStockQuotes() => customStatement('DELETE FROM stock_quote_cache');

  Future<void> _ensureNewsCacheTables() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS market_news_caches (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        category TEXT NOT NULL UNIQUE,
        found INTEGER NOT NULL DEFAULT 0,
        summary_date TEXT,
        model TEXT,
        news_count INTEGER,
        summary_json TEXT,
        created_at TEXT,
        updated_at TEXT,
        cached_at TEXT NOT NULL
      )
    ''');

    await customStatement('''
      CREATE TABLE IF NOT EXISTS company_news_caches (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        symbol TEXT NOT NULL UNIQUE,
        found INTEGER NOT NULL DEFAULT 0,
        summary_date TEXT,
        model TEXT,
        news_count INTEGER,
        summary_json TEXT,
        created_at TEXT,
        updated_at TEXT,
        cached_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> _ensurePortfolioDiagnosisCacheTable() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS portfolio_diagnosis_caches (
        payload_key TEXT NOT NULL PRIMARY KEY,
        diagnosis_json TEXT NOT NULL,
        model TEXT,
        cached_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> _migrateLegacyCashHoldingsToCashAccounts() async {
    final cashAssetRows = await (select(
      assets,
    )..where((table) => table.assetType.equals('현금'))).get();
    final cashAssetIds = cashAssetRows
        .map((row) => row.id)
        .toList(growable: false);
    if (cashAssetIds.isEmpty) return;

    final legacyHoldings = await (select(
      holdings,
    )..where((table) => table.assetId.isIn(cashAssetIds))).get();
    if (legacyHoldings.isEmpty) return;

    await transaction(() async {
      for (final holding in legacyHoldings) {
        final unitPrice = holding.currentPrice != 0
            ? holding.currentPrice
            : (holding.averagePrice != 0 ? holding.averagePrice : 1.0);
        final balance = holding.quantity * unitPrice;

        final insertedCashAccountId = await customInsert(
          '''
          INSERT INTO cash_accounts
          (asset_id, client_id, hidden, currency_code, name, base_balance, balance, note, sort_order)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          ''',
          variables: [
            Variable.withInt(holding.assetId),
            Variable.withString(_uuid.v4()),
            Variable.withInt(holding.hidden ? 1 : 0),
            Variable.withString(holding.currencyCode),
            Variable.withString(holding.name),
            Variable.withReal(balance),
            Variable.withReal(balance),
            Variable.withString(holding.note),
            Variable.withInt(holding.sortOrder),
          ],
        );

        final legacyTransactions = await (select(
          transactions,
        )..where((table) => table.holdingId.equals(holding.id))).get();
        for (final tx in legacyTransactions) {
          final amountText = tx.amount.trim().isNotEmpty
              ? tx.amount
              : _formatPlainNumber(_parseTransactionNumber(tx.quantity));
          await customInsert(
            '''
            INSERT INTO cash_transactions
            (asset_id, cash_account_id, client_id, date, type, name, amount, sort_order)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ''',
            variables: [
              Variable.withInt(tx.assetId ?? holding.assetId),
              Variable.withInt(insertedCashAccountId),
              Variable.withString(_uuid.v4()),
              Variable.withString(tx.date),
              Variable.withString(tx.type),
              Variable.withString(tx.name),
              Variable.withString(amountText),
              Variable.withInt(tx.sortOrder),
            ],
          );
        }
      }

      await (delete(transactions)..where(
            (table) =>
                table.holdingId.isIn(legacyHoldings.map((e) => e.id).toList()),
          ))
          .go();
      await (delete(holdings)..where(
            (table) => table.id.isIn(legacyHoldings.map((e) => e.id).toList()),
          ))
          .go();
    });
  }

  Future<void> _backfillCashAccountBaseBalances() async {
    final accountRows = await customSelect(
      'SELECT id, balance FROM cash_accounts',
    ).get();

    for (final accountRow in accountRows) {
      final cashAccountId = accountRow.read<int>('id');
      final currentBalance =
          (accountRow.data['balance'] as num?)?.toDouble() ?? 0.0;
      final transactionRows = await customSelect(
        '''
        SELECT type, amount
        FROM cash_transactions
        WHERE cash_account_id = ?
        ORDER BY date ASC, sort_order ASC, id ASC
        ''',
        variables: [Variable.withInt(cashAccountId)],
      ).get();

      var transactionDelta = 0.0;
      for (final row in transactionRows) {
        final amount = _parseTransactionNumber(row.read<String>('amount'));
        switch (_normalizeTransactionType(row.read<String>('type'))) {
          case '입금':
          case '매도':
            transactionDelta += amount;
            break;
          case '출금':
          case '매수':
            transactionDelta -= amount;
            break;
          case '환전':
          case '이체':
            transactionDelta += amount;
            break;
        }
      }

      final baseBalance = currentBalance - transactionDelta;
      await customStatement(
        'UPDATE cash_accounts SET base_balance = ? WHERE id = ?',
        [baseBalance, cashAccountId],
      );
    }
  }

  Future<void> saveAssetAllocationTargets(Map<int, double> targets) async {
    await transaction(() async {
      await delete(assetAllocationTargets).go();

      for (final entry in targets.entries) {
        await into(assetAllocationTargets).insert(
          AssetAllocationTargetsCompanion.insert(
            assetId: entry.key,
            targetRatio: entry.value,
          ),
        );
      }
    });
  }

  Future<double?> fetchLatestExchangeRate({
    String currencyPair = 'USD/KRW',
  }) async {
    final row =
        await (select(exchangeRates)
              ..where((table) => table.currencyPair.equals(currencyPair))
              ..orderBy([(table) => OrderingTerm.desc(table.recordedAt)])
              ..limit(1))
            .getSingleOrNull();
    return row?.rate;
  }

  Future<void> saveExchangeRate({
    required String currencyPair,
    required double rate,
    String source = 'manual',
    String? recordedAt,
  }) async {
    await into(exchangeRates).insert(
      ExchangeRatesCompanion.insert(
        currencyPair: currencyPair,
        rate: rate,
        recordedAt: recordedAt ?? DateTime.now().toIso8601String(),
        source: Value(source),
      ),
    );
  }

  Future<void> removeLegacySeededCashHoldings() async {
    // Legacy cash conversion is already performed by the schema migration.
    // A display name cannot distinguish a seed from a user's real account.
  }

  Future<bool> hasPendingSyncChanges() async {
    for (final table in const [
      'assets',
      'holdings',
      'cash_accounts',
      'transaction_events',
      'transaction_lines',
      'snapshot_notes',
    ]) {
      if (table == 'snapshot_notes' && !await _tableExists(table)) continue;
      final rows = await customSelect(
        'SELECT 1 FROM $table WHERE dirty = 1 LIMIT 1',
      ).get();
      if (rows.isNotEmpty) return true;
    }
    return false;
  }

  Future<String?> localDataOwner() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS local_data_scope (id INTEGER PRIMARY KEY CHECK (id = 1), user_id TEXT NOT NULL)',
    );
    final rows = await customSelect(
      'SELECT user_id FROM local_data_scope WHERE id = 1',
    ).get();
    return rows.isEmpty ? null : rows.first.read<String>('user_id');
  }

  Future<bool> hasLocalCoreData() async {
    for (final table in const [
      'assets',
      'daily_investment_reviews',
      'daily_portfolio_snapshots',
      'snapshot_notes',
    ]) {
      if (table == 'snapshot_notes' && !await _tableExists(table)) continue;
      final rows = await customSelect('SELECT 1 FROM $table LIMIT 1').get();
      if (rows.isNotEmpty) return true;
    }
    return false;
  }

  Future<void> assignLocalDataOwner(String userId) async {
    await localDataOwner();
    await customStatement(
      'INSERT OR REPLACE INTO local_data_scope (id, user_id) VALUES (1, ?)',
      [userId],
    );
  }

  Future<String> exportReviewBackup(String? owner) => transaction(() async {
    if (await localDataOwner() != owner) {
      throw StateError('일지 소유 계정을 확인해 주세요.');
    }
    final reviews = await select(dailyInvestmentReviews).get();
    return jsonEncode({
      'format': 'moneyfy-journal-v1',
      'owner': owner,
      'reviews': [for (final row in reviews) row.toJson()],
    });
  });

  Future<int> importReviewBackup(
    String backup,
    String owner, {
    bool allowUnscoped = false,
  }) => _mergeReviewBackup(
    backup,
    owner,
    allowUnscoped: allowUnscoped,
    fromDeviceArchive: false,
  );

  Future<int> _mergeReviewBackup(
    String backup,
    String owner, {
    required bool allowUnscoped,
    required bool fromDeviceArchive,
  }) => transaction(() async {
    if (await localDataOwner() != owner) throw StateError('일지 소유 계정이 다릅니다.');
    final data = jsonDecode(backup);
    if (data is! Map ||
        data['format'] != 'moneyfy-journal-v1' ||
        !data.containsKey('owner') ||
        data['reviews'] is! List ||
        (data['owner'] != owner && !(allowUnscoped && data['owner'] == null))) {
      throw const FormatException('이 계정의 투자 일지 백업을 선택해 주세요.');
    }
    var count = 0;
    for (final json in data['reviews'] as List) {
      final row = DailyInvestmentReview.fromJson(
        Map<String, dynamic>.from(json as Map),
      );
      if (!fromDeviceArchive) {
        final validDates = [
          row.reviewDate,
          row.createdAt,
          row.updatedAt,
          ?row.completedAt,
        ].every((value) => DateTime.tryParse(value) != null);
        final validTags =
            [
                  row.selectedDecisionTags,
                  row.selectedNoTradeReasons,
                  row.selectedEmotions,
                ]
                .map(jsonDecode)
                .every(
                  (tags) => tags is List && tags.every((tag) => tag is String),
                );
        if (!validDates ||
            !validTags ||
            !DailyInvestmentReviewStatus.values.any(
              (value) => value.name == row.status,
            ) ||
            !DailyInvestmentReviewMode.values.any(
              (value) => value.name == row.mode,
            ) ||
            !DailyInvestmentReviewPrincipleCheck.values.any(
              (value) => value.name == row.principleCheck,
            )) {
          throw const FormatException('일지 백업의 날짜 또는 기록 형식이 올바르지 않습니다.');
        }
      }
      final existing = await (select(
        dailyInvestmentReviews,
      )..where((t) => t.reviewDate.equals(row.reviewDate))).getSingleOrNull();
      if (existing != null &&
          !DateTime.parse(
            row.updatedAt,
          ).isAfter(DateTime.parse(existing.updatedAt))) {
        continue;
      }
      final values = row
          .toCompanion(false)
          .copyWith(
            id: existing == null ? const Value.absent() : Value(existing.id),
          );
      await into(dailyInvestmentReviews).insertOnConflictUpdate(values);
      count++;
    }
    return count;
  });

  Future<void> _archiveReviewsBeforeReplacement(String? owner) async {
    if ((await (select(dailyInvestmentReviews)..limit(1)).get()).isEmpty) {
      return;
    }
    await customStatement(
      'CREATE TABLE IF NOT EXISTS local_review_archives (owner TEXT PRIMARY KEY, backup TEXT NOT NULL)',
    );
    await customStatement(
      'INSERT OR REPLACE INTO local_review_archives (owner, backup) VALUES (?, ?)',
      // Unowned legacy entries must never be restored into a signed-in account.
      [owner ?? 'unassigned:${_uuid.v4()}', await exportReviewBackup(owner)],
    );
  }

  Future<void> _restoreAccountReviewArchive(String owner) async {
    if (!await _tableExists('local_review_archives')) return;
    final row = await customSelect(
      'SELECT backup FROM local_review_archives WHERE owner = ?',
      variables: [Variable.withString(owner)],
    ).getSingleOrNull();
    if (row == null) return;
    await _mergeReviewBackup(
      row.read<String>('backup'),
      owner,
      allowUnscoped: false,
      fromDeviceArchive: true,
    );
    await customStatement('DELETE FROM local_review_archives WHERE owner = ?', [
      owner,
    ]);
  }

  Future<void> clearAllLocalUserData() async {
    await transaction(() async {
      if (await _tableExists('local_review_archives')) {
        await customStatement('DELETE FROM local_review_archives');
      }
      if (await _tableExists('local_data_scope')) {
        await customStatement('DELETE FROM local_data_scope');
      }
      if (await _tableExists('mcp_write_receipts')) {
        // Preserve request IDs so a retry cannot recreate a previously saved trade.
        await customStatement(
          'UPDATE mcp_write_receipts SET command = ?, result = ?',
          ['', '{"invalidated":true}'],
        );
      }
      await clearStockQuotes();
      await delete(companyNewsCaches).go();
      await delete(marketNewsCaches).go();
      await delete(dailyInvestmentReviews).go();
      if (await _tableExists('portfolio_diagnosis_caches')) {
        await customStatement('DELETE FROM portfolio_diagnosis_caches');
      }
      if (await _tableExists('snapshot_notes')) {
        await customStatement('DELETE FROM snapshot_notes');
      }
      if (await _tableExists('daily_portfolio_snapshot_cash_accounts')) {
        await customStatement(
          'DELETE FROM daily_portfolio_snapshot_cash_accounts',
        );
      }
      await delete(dailyPortfolioSnapshotHoldingItems).go();
      await delete(dailyPortfolioSnapshotItems).go();
      await delete(dailyPortfolioSnapshots).go();
      await delete(portfolioDailyReturns).go();
      await delete(assetAllocationTargets).go();
      await delete(transactionLines).go();
      await delete(transactionEvents).go();
      await delete(cashTransactions).go();
      await delete(cashAccounts).go();
      await delete(transactions).go();
      await delete(holdings).go();
      await delete(assets).go();
      await delete(exchangeRates).go();
    });
  }

  Future<void> saveMarketNewsCache({
    required String category,
    required bool found,
    required String? summaryDate,
    required String? model,
    required int? newsCount,
    required Map<String, dynamic>? summary,
    required String? createdAt,
    required String? updatedAt,
  }) async {
    await transaction(() async {
      // Older local schemas may have allowed duplicate categories, so replace
      // any existing rows explicitly before saving the latest payload.
      await (delete(
        marketNewsCaches,
      )..where((table) => table.category.equals(category))).go();
      await into(marketNewsCaches).insert(
        MarketNewsCachesCompanion.insert(
          category: category,
          found: Value(found),
          summaryDate: Value(summaryDate),
          model: Value(model),
          newsCount: Value(newsCount),
          summaryJson: Value(summary == null ? null : jsonEncode(summary)),
          createdAt: Value(createdAt),
          updatedAt: Value(updatedAt),
          cachedAt: _syncTimestamp(),
        ),
      );
    });
  }

  Future<Map<String, dynamic>?> fetchMarketNewsCache({
    String category = 'general',
  }) async {
    final row =
        await (select(marketNewsCaches)
              ..where((table) => table.category.equals(category))
              ..orderBy([
                (table) => OrderingTerm.desc(table.cachedAt),
                (table) => OrderingTerm.desc(table.id),
              ])
              ..limit(1))
            .getSingleOrNull();
    if (row == null) return null;
    return <String, dynamic>{
      'category': row.category,
      'found': row.found,
      'summary_date': row.summaryDate,
      'model': row.model,
      'news_count': row.newsCount,
      'summary': row.summaryJson == null
          ? null
          : jsonDecode(row.summaryJson!) as Map<String, dynamic>,
      'created_at': row.createdAt,
      'updated_at': row.updatedAt,
      'cached_at': row.cachedAt,
    };
  }

  Future<void> replaceCompanyNewsCaches(
    List<Map<String, dynamic>> items,
  ) async {
    await transaction(() async {
      await delete(companyNewsCaches).go();
      for (final item in items) {
        await into(companyNewsCaches).insert(
          CompanyNewsCachesCompanion.insert(
            symbol: '${item['symbol'] ?? ''}',
            found: Value(item['found'] == true),
            summaryDate: Value(item['summary_date']?.toString()),
            model: Value(item['model']?.toString()),
            newsCount: Value(
              item['news_count'] is num
                  ? (item['news_count'] as num).toInt()
                  : int.tryParse('${item['news_count'] ?? ''}'),
            ),
            summaryJson: Value(
              item['summary'] is Map ? jsonEncode(item['summary']) : null,
            ),
            createdAt: Value(item['created_at']?.toString()),
            updatedAt: Value(item['updated_at']?.toString()),
            cachedAt: _syncTimestamp(),
          ),
        );
      }
    });
  }

  Future<List<Map<String, dynamic>>> fetchCompanyNewsCaches() async {
    final rows = await (select(
      companyNewsCaches,
    )..orderBy([(table) => OrderingTerm.asc(table.symbol)])).get();
    return rows
        .map(
          (row) => <String, dynamic>{
            'symbol': row.symbol,
            'found': row.found,
            'summary_date': row.summaryDate,
            'model': row.model,
            'news_count': row.newsCount,
            'summary': row.summaryJson == null
                ? null
                : jsonDecode(row.summaryJson!) as Map<String, dynamic>,
            'created_at': row.createdAt,
            'updated_at': row.updatedAt,
            'cached_at': row.cachedAt,
          },
        )
        .toList(growable: false);
  }

  Future<Map<String, String>> fetchVisibleHoldingSymbolAssetTypes() async {
    final rows = await customSelect('''
      SELECT UPPER(TRIM(h.symbol)) AS symbol,
             COALESCE(h.instrument_asset_type, a.asset_type) AS asset_type
      FROM holdings h
      INNER JOIN assets a ON a.id = h.asset_id
	      WHERE h.deleted_at IS NULL
	        AND a.deleted_at IS NULL AND a.closed_at IS NULL
	        AND h.hidden = 0
	        AND a.hidden = 0
	        AND h.quantity > 0
	        AND TRIM(COALESCE(h.symbol, '')) <> ''
	      ''').get();

    final symbolAssetTypeMap = <String, String>{};
    for (final row in rows) {
      final symbol = (row.read<String?>('symbol') ?? '').trim().toUpperCase();
      final assetType = (row.read<String?>('asset_type') ?? '').trim();
      if (symbol.isEmpty) continue;

      if (assetType == '코인') {
        symbolAssetTypeMap[symbol] = '코인';
      } else if (!symbolAssetTypeMap.containsKey(symbol)) {
        symbolAssetTypeMap[symbol] = assetType.isEmpty ? '주식' : assetType;
      }
    }

    return symbolAssetTypeMap;
  }

  Future<void> savePortfolioDiagnosisCache({
    required String payloadKey,
    required Map<String, dynamic> diagnosis,
    String? model,
  }) async {
    await _ensurePortfolioDiagnosisCacheTable();
    await customStatement(
      '''
      INSERT INTO portfolio_diagnosis_caches (payload_key, diagnosis_json, model, cached_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(payload_key) DO UPDATE SET
        diagnosis_json = excluded.diagnosis_json,
        model = excluded.model,
        cached_at = excluded.cached_at
      ''',
      [payloadKey, jsonEncode(diagnosis), model, _syncTimestamp()],
    );
  }

  Future<Map<String, dynamic>?> fetchPortfolioDiagnosisCache({
    required String payloadKey,
  }) async {
    await _ensurePortfolioDiagnosisCacheTable();
    final row = await customSelect(
      '''
      SELECT diagnosis_json, model, cached_at
      FROM portfolio_diagnosis_caches
      WHERE payload_key = ?
      LIMIT 1
      ''',
      variables: [Variable.withString(payloadKey)],
      readsFrom: {},
    ).getSingleOrNull();
    if (row == null) return null;

    final diagnosisJson = row.read<String?>('diagnosis_json');
    if (diagnosisJson == null || diagnosisJson.trim().isEmpty) return null;

    final decoded = jsonDecode(diagnosisJson);
    if (decoded is! Map) return null;
    return {
      'diagnosis': Map<String, dynamic>.from(
        decoded.map((key, value) => MapEntry('$key', value)),
      ),
      'model': row.read<String?>('model'),
      'cached_at': row.read<String?>('cached_at'),
    };
  }

  Future<Map<String, Object?>> buildDirtySyncPayload() async {
    final dirtyAssetRows = await (select(
      assets,
    )..where((table) => table.dirty.equals(true))).get();
    final dirtyHoldingRows = await (select(
      holdings,
    )..where((table) => table.dirty.equals(true))).get();
    final dirtyCashAccountRows = await (select(
      cashAccounts,
    )..where((table) => table.dirty.equals(true))).get();
    final dirtyTransactionEventRows = await (select(
      transactionEvents,
    )..where((table) => table.dirty.equals(true))).get();
    final dirtyTransactionLineRows = await (select(
      transactionLines,
    )..where((table) => table.dirty.equals(true))).get();
    final dirtySnapshotNoteRows = await customSelect('''
      SELECT snapshot_date, note, last_modified_at
      FROM snapshot_notes
      WHERE dirty = 1
      ORDER BY snapshot_date ASC
      ''').get();

    final assetClientIdById = {
      for (final row in await select(assets).get())
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.id: row.clientId!,
    };
    final holdingClientIdById = {
      for (final row in await select(holdings).get())
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.id: row.clientId!,
    };
    final cashAccountClientIdById = {
      for (final row in await select(cashAccounts).get())
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.id: row.clientId!,
    };
    final transactionEventClientIdById = {
      for (final row in await select(transactionEvents).get())
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.id: row.clientId!,
    };

    final assetRows = dirtyAssetRows
        .where((row) => row.clientId != null && row.clientId!.isNotEmpty)
        .map(
          (row) => <String, Object?>{
            'client_id': row.clientId,
            'last_modified_at': row.lastModifiedAt ?? _syncTimestamp(),
            'deleted_at': row.deletedAt,
            'asset_type': row.assetType,
            'title': row.title,
            'alias': row.alias,
            'currency_code': row.currencyCode,
            'value': row.value,
            'change': row.change,
            'icon_code_point': row.iconCodePoint,
            'quantity_label': row.quantityLabel,
            'quantity_value': row.quantityValue,
            'average_label': row.averageLabel,
            'average_value': row.averageValue,
            'note': row.note,
            'sort_order': row.sortOrder,
          },
        )
        .toList(growable: false);

    final holdingRows = dirtyHoldingRows
        .where((row) => row.clientId != null && row.clientId!.isNotEmpty)
        .map((row) {
          final assetClientId = assetClientIdById[row.assetId];
          if (assetClientId == null || assetClientId.isEmpty) {
            return null;
          }
          return <String, Object?>{
            'client_id': row.clientId,
            'last_modified_at': row.lastModifiedAt ?? _syncTimestamp(),
            'asset_client_id': assetClientId,
            'deleted_at': row.deletedAt,
            if (row.instrumentAssetType != null)
              'instrument_asset_type': row.instrumentAssetType,
            'currency_code': row.currencyCode,
            'market_updated_at': row.marketUpdatedAt,
            'exchange_code': row.exchangeCode,
            'name': row.name,
            'symbol': row.symbol,
            'quantity': row.quantity,
            'average_price': row.averagePrice,
            'average_price_source': row.averagePriceSource,
            'average_price_krw': row.averagePriceKrw,
            'average_purchase_fx_rate': row.averagePurchaseFxRate,
            'cost_basis_krw': row.costBasisKrw,
            'current_price': row.currentPrice,
            'note': row.note,
            'sort_order': row.sortOrder,
          };
        })
        .whereType<Map<String, Object?>>()
        .toList(growable: false);

    final cashAccountRows = dirtyCashAccountRows
        .where((row) => row.clientId != null && row.clientId!.isNotEmpty)
        .map((row) {
          final assetClientId = assetClientIdById[row.assetId];
          if (assetClientId == null || assetClientId.isEmpty) {
            return null;
          }
          return <String, Object?>{
            'client_id': row.clientId,
            'last_modified_at': row.lastModifiedAt ?? _syncTimestamp(),
            'asset_client_id': assetClientId,
            'deleted_at': row.deletedAt,
            'currency_code': row.currencyCode,
            'name': row.name,
            'base_balance': row.baseBalance,
            'balance': row.balance,
            'note': row.note,
            'sort_order': row.sortOrder,
          };
        })
        .whereType<Map<String, Object?>>()
        .toList(growable: false);

    final transactionEventRows = dirtyTransactionEventRows
        .where((row) => row.clientId != null && row.clientId!.isNotEmpty)
        .map(
          (row) => <String, Object?>{
            'client_id': row.clientId,
            'last_modified_at': row.lastModifiedAt ?? _syncTimestamp(),
            'deleted_at': row.deletedAt,
            'occurred_at': row.occurredAt,
            'kind': row.kind,
            'related_move_client_id': row.relatedMoveClientId,
            'title': row.title,
            'memo': row.memo,
            'source': row.source,
            'flow_category': row.flowCategory,
            'legacy_source_table': row.legacySourceTable,
            'legacy_source_id': row.legacySourceId,
            'sort_order': row.sortOrder,
          },
        )
        .toList(growable: false);

    final transactionLineRows = dirtyTransactionLineRows
        .where((row) => row.clientId != null && row.clientId!.isNotEmpty)
        .map((row) {
          final eventClientId = transactionEventClientIdById[row.eventId];
          final assetClientId = row.assetId == null
              ? null
              : assetClientIdById[row.assetId!];
          final holdingClientId = row.holdingId == null
              ? null
              : holdingClientIdById[row.holdingId!];
          final cashAccountClientId = row.cashAccountId == null
              ? null
              : cashAccountClientIdById[row.cashAccountId!];
          if (eventClientId == null || eventClientId.isEmpty) return null;
          if (row.assetId != null &&
              (assetClientId == null || assetClientId.isEmpty)) {
            return null;
          }
          if (row.holdingId != null &&
              (holdingClientId == null || holdingClientId.isEmpty)) {
            return null;
          }
          if (row.cashAccountId != null &&
              (cashAccountClientId == null || cashAccountClientId.isEmpty)) {
            return null;
          }
          return <String, Object?>{
            'client_id': row.clientId,
            'last_modified_at': row.lastModifiedAt ?? _syncTimestamp(),
            'event_client_id': eventClientId,
            'asset_client_id': assetClientId,
            'holding_client_id': holdingClientId,
            'cash_account_client_id': cashAccountClientId,
            'deleted_at': row.deletedAt,
            'legacy_source_table': row.legacySourceTable,
            'legacy_source_id': row.legacySourceId,
            'action': row.action,
            'currency_code': row.currencyCode,
            'quantity_delta': row.quantityDelta,
            'cash_delta': row.cashDelta,
            'unit_price': row.unitPrice,
            'gross_amount': row.grossAmount,
            'fee_amount': row.feeAmount,
            'tax_amount': row.taxAmount,
            'cost_basis_delta': row.costBasisDelta,
            'cost_basis_source_delta': row.costBasisSourceDelta,
            'realized_pnl': row.realizedPnl,
            'realized_pnl_source': row.realizedPnlSource,
            'fx_rate': row.fxRate,
            'sort_order': row.sortOrder,
          };
        })
        .whereType<Map<String, Object?>>()
        .toList(growable: false);
    final snapshotNoteRows = dirtySnapshotNoteRows
        .map(
          (row) => <String, Object?>{
            'snapshot_date': row.read<String>('snapshot_date'),
            'note': row.read<String>('note'),
            'last_modified_at':
                row.read<String?>('last_modified_at') ?? _syncTimestamp(),
          },
        )
        .toList(growable: false);

    return {
      'payload_version': 4,
      'schema_mode': 'ledger_only_delta',
      'assets': assetRows,
      'holdings': holdingRows,
      'cash_accounts': cashAccountRows,
      'transaction_events': transactionEventRows,
      'transaction_lines': transactionLineRows,
      'snapshot_notes': snapshotNoteRows,
    };
  }

  Future<SyncSafetySnapshot> fetchSyncSafetySnapshot() async {
    final row = await customSelect(
      '''
      SELECT
        (SELECT COUNT(*) FROM assets WHERE deleted_at IS NULL) AS asset_row_count,
        COUNT(*) AS holding_row_count,
        COALESCE(SUM(quantity), 0) AS holding_quantity_sum,
        COALESCE(SUM(quantity * current_price), 0) AS holding_valuation_sum,
        COALESCE(SUM(cost_basis_krw), 0) AS holding_purchase_amount_sum,
        COALESCE(SUM(CASE WHEN ABS(quantity) <= ? THEN 1 ELSE 0 END), 0) AS zero_quantity_count,
        COALESCE(SUM(CASE WHEN ABS(average_price) <= ? THEN 1 ELSE 0 END), 0) AS zero_average_price_count,
        COALESCE(SUM(CASE WHEN ABS(quantity * current_price) <= ? THEN 1 ELSE 0 END), 0) AS zero_valuation_count,
        COALESCE(SUM(CASE WHEN currency_code = 'USD' AND ABS(average_price_source) <= ? THEN 1 ELSE 0 END), 0) AS null_or_zero_source_average_count,
        COALESCE(SUM(CASE WHEN currency_code = 'USD' AND ABS(average_purchase_fx_rate) <= ? THEN 1 ELSE 0 END), 0) AS null_or_zero_average_fx_count
      FROM holdings
      WHERE deleted_at IS NULL
    ''',
      variables: [
        Variable.withReal(performanceCalculationTolerance),
        Variable.withReal(performanceCalculationTolerance),
        Variable.withReal(performanceCalculationTolerance),
        Variable.withReal(performanceCalculationTolerance),
        Variable.withReal(performanceCalculationTolerance),
      ],
      readsFrom: {assets, holdings},
    ).getSingle();

    return SyncSafetySnapshot(
      assetRowCount: row.read<int>('asset_row_count'),
      holdingRowCount: row.read<int>('holding_row_count'),
      holdingQuantitySum: row.read<double>('holding_quantity_sum'),
      holdingValuationSum: row.read<double>('holding_valuation_sum'),
      holdingPurchaseAmountSum: row.read<double>('holding_purchase_amount_sum'),
      zeroQuantityCount: row.read<int>('zero_quantity_count'),
      zeroAveragePriceCount: row.read<int>('zero_average_price_count'),
      zeroValuationCount: row.read<int>('zero_valuation_count'),
      nullOrZeroSourceAverageCount: row.read<int>(
        'null_or_zero_source_average_count',
      ),
      nullOrZeroAverageFxCount: row.read<int>('null_or_zero_average_fx_count'),
    );
  }

  List<SyncSafetyIssue> compareSyncSafetySnapshots({
    required SyncSafetySnapshot before,
    required SyncSafetySnapshot after,
    double tolerance = 0.000001,
  }) {
    final issues = <SyncSafetyIssue>[];
    void compareInt(String metric, int beforeValue, int afterValue) {
      if (beforeValue != afterValue) {
        issues.add(
          SyncSafetyIssue(
            metric: metric,
            beforeValue: beforeValue,
            afterValue: afterValue,
          ),
        );
      }
    }

    void compareDouble(String metric, double beforeValue, double afterValue) {
      if ((beforeValue - afterValue).abs() > tolerance) {
        issues.add(
          SyncSafetyIssue(
            metric: metric,
            beforeValue: beforeValue,
            afterValue: afterValue,
          ),
        );
      }
    }

    compareInt('asset_row_count', before.assetRowCount, after.assetRowCount);
    compareInt(
      'holding_row_count',
      before.holdingRowCount,
      after.holdingRowCount,
    );
    compareDouble(
      'holding_quantity_sum',
      before.holdingQuantitySum,
      after.holdingQuantitySum,
    );
    compareDouble(
      'holding_valuation_sum',
      before.holdingValuationSum,
      after.holdingValuationSum,
    );
    compareDouble(
      'holding_purchase_amount_sum',
      before.holdingPurchaseAmountSum,
      after.holdingPurchaseAmountSum,
    );
    compareInt(
      'zero_quantity_count',
      before.zeroQuantityCount,
      after.zeroQuantityCount,
    );
    compareInt(
      'zero_average_price_count',
      before.zeroAveragePriceCount,
      after.zeroAveragePriceCount,
    );
    compareInt(
      'zero_valuation_count',
      before.zeroValuationCount,
      after.zeroValuationCount,
    );
    compareInt(
      'null_or_zero_source_average_count',
      before.nullOrZeroSourceAverageCount,
      after.nullOrZeroSourceAverageCount,
    );
    compareInt(
      'null_or_zero_average_fx_count',
      before.nullOrZeroAverageFxCount,
      after.nullOrZeroAverageFxCount,
    );
    return issues;
  }

  Future<void> markDirtySyncPayloadAsSynced(
    Map<String, Object?> payload,
    Map<String, Object?>? acceptedClientIds,
  ) async {
    await transaction(() async {
      // Only acknowledge the exact revision that was sent. Edits made while
      // the network request was in flight must remain eligible for the next sync.
      final current = await buildDirtySyncPayload();
      await _clearDirtyByClientIds(
        'assets',
        _unchangedAcceptedIds(payload, current, acceptedClientIds, 'assets'),
      );
      await _clearDirtyByClientIds(
        'holdings',
        _unchangedAcceptedIds(payload, current, acceptedClientIds, 'holdings'),
      );
      await _clearDirtyByClientIds(
        'cash_accounts',
        _unchangedAcceptedIds(
          payload,
          current,
          acceptedClientIds,
          'cash_accounts',
        ),
      );
      await _clearDirtyByClientIds(
        'transaction_events',
        _unchangedAcceptedIds(
          payload,
          current,
          acceptedClientIds,
          'transaction_events',
        ),
      );
      await _clearDirtyByClientIds(
        'transaction_lines',
        _unchangedAcceptedIds(
          payload,
          current,
          acceptedClientIds,
          'transaction_lines',
        ),
      );
      await _clearSnapshotNoteDirtyByDates(
        _unchangedAcceptedIds(
          payload,
          current,
          acceptedClientIds,
          'snapshot_notes',
          idKey: 'snapshot_date',
        ),
      );
    });
  }

  List<String> _unchangedAcceptedIds(
    Map<String, Object?> sent,
    Map<String, Object?> current,
    Map<String, Object?>? accepted,
    String table, {
    String idKey = 'client_id',
  }) {
    final acceptedIds = idKey == 'snapshot_date'
        ? _acceptedOrPayloadSnapshotDates(accepted, sent, table)
        : _acceptedOrPayloadClientIds(accepted, sent, table);
    final sentRows = {
      for (final row in (sent[table] as List? ?? const []).whereType<Map>())
        if (row[idKey] != null) '${row[idKey]}': jsonEncode(row),
    };
    final currentRows = {
      for (final row in (current[table] as List? ?? const []).whereType<Map>())
        if (row[idKey] != null) '${row[idKey]}': jsonEncode(row),
    };
    return acceptedIds
        .where((id) => sentRows[id] != null && sentRows[id] == currentRows[id])
        .toList();
  }

  List<String> _acceptedOrPayloadClientIds(
    Map<String, Object?>? acceptedClientIds,
    Map<String, Object?> payload,
    String key,
  ) {
    final accepted = acceptedClientIds?[key];
    if (accepted is List) {
      return accepted
          .map((value) => value?.toString() ?? '')
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
    }
    return _payloadClientIds(payload[key]);
  }

  List<String> _payloadClientIds(Object? rawRows) {
    if (rawRows is! List) return const [];
    return rawRows
        .whereType<Map>()
        .map((row) => row['client_id']?.toString() ?? '')
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }

  List<String> _acceptedOrPayloadSnapshotDates(
    Map<String, Object?>? acceptedRows,
    Map<String, Object?> payload,
    String key,
  ) {
    final accepted = acceptedRows?[key];
    if (accepted is List) {
      return accepted
          .map((value) => value?.toString() ?? '')
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
    }
    return _payloadSnapshotDates(payload[key]);
  }

  List<String> _payloadSnapshotDates(Object? rawRows) {
    if (rawRows is! List) return const [];
    return rawRows
        .whereType<Map>()
        .map((row) => row['snapshot_date']?.toString() ?? '')
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> _clearDirtyByClientIds(
    String tableName,
    List<String> clientIds,
  ) async {
    if (clientIds.isEmpty) return;
    final placeholders = List.filled(clientIds.length, '?').join(', ');
    await customStatement(
      'UPDATE $tableName SET dirty = 0 WHERE client_id IN ($placeholders)',
      clientIds,
    );
  }

  Future<void> _clearSnapshotNoteDirtyByDates(
    List<String> snapshotDates,
  ) async {
    if (snapshotDates.isEmpty) return;
    final placeholders = List.filled(snapshotDates.length, '?').join(', ');
    await customStatement(
      'UPDATE snapshot_notes SET dirty = 0 WHERE snapshot_date IN ($placeholders)',
      snapshotDates,
    );
  }

  Future<void> replaceLocalSyncData(
    Map<String, dynamic> payload, {
    bool requireCleanLocal = false,
    String? ownerId,
    bool enforceOwnerMatch = false,
    String? expectedOwnerId,
    bool requireOwnerlessMatch = false,
    bool Function()? canApply,
  }) async {
    final rawAssets =
        [
              ...(payload['assets'] as List? ?? const []),
              ...(payload['historical_assets'] as List? ?? const []),
            ]
            .whereType<Map>()
            .map((row) => row.map((key, value) => MapEntry('$key', value)))
            .toList(growable: false);
    final rawHoldings = (payload['holdings'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => row.map((key, value) => MapEntry('$key', value)))
        .toList(growable: false);
    final rawTransactions = (payload['transactions'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => row.map((key, value) => MapEntry('$key', value)))
        .toList(growable: false);
    final rawCashAccounts = (payload['cash_accounts'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => row.map((key, value) => MapEntry('$key', value)))
        .toList(growable: false);
    final rawCashTransactions =
        (payload['cash_transactions'] as List? ?? const [])
            .whereType<Map>()
            .map((row) => row.map((key, value) => MapEntry('$key', value)))
            .toList(growable: false);
    final rawTransactionEvents =
        (payload['transaction_events'] as List? ?? const [])
            .whereType<Map>()
            .map((row) => row.map((key, value) => MapEntry('$key', value)))
            .toList(growable: false);
    final rawTransactionLines =
        (payload['transaction_lines'] as List? ?? const [])
            .whereType<Map>()
            .map((row) => row.map((key, value) => MapEntry('$key', value)))
            .toList(growable: false);

    final localAssetRows = await select(assets).get();
    final localAssetHiddenByClientId = {
      for (final row in localAssetRows)
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.clientId!: row.hidden,
    };
    final localAssetClientIdById = {
      for (final row in localAssetRows)
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.id: row.clientId!,
    };
    final localTargetRatioByAssetClientId = {
      for (final row in await select(assetAllocationTargets).get())
        if (localAssetClientIdById[row.assetId] != null)
          localAssetClientIdById[row.assetId]!: row.targetRatio,
    };
    final localHoldingByClientId = {
      for (final row in await select(holdings).get())
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.clientId!: row,
    };
    final localCashAccountHiddenByClientId = {
      for (final row in await select(cashAccounts).get())
        if (row.clientId != null && row.clientId!.isNotEmpty)
          row.clientId!: row.hidden,
    };

    bool sameClientIds(
      Iterable<String?> local,
      List<Map<String, dynamic>> remote,
    ) {
      final localIds = local
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet();
      final remoteIds = remote
          .map((row) => _nullableString(row['client_id']))
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet();
      return localIds.length == local.length &&
          remoteIds.length == remote.length &&
          localIds.length == remoteIds.length &&
          localIds.containsAll(remoteIds);
    }

    await transaction(() async {
      if (canApply != null && !canApply()) {
        throw StateError('계정이 변경되어 서버 데이터를 적용하지 않았습니다.');
      }
      if (enforceOwnerMatch && await localDataOwner() != expectedOwnerId) {
        throw StateError('로컬 데이터의 계정이 변경되어 서버 데이터를 적용하지 않았습니다.');
      }
      if (requireCleanLocal && await hasPendingSyncChanges()) {
        throw StateError('미동기화 로컬 변경이 있어 서버 데이터로 교체할 수 없습니다.');
      }
      final preserveOwnerlessReviews =
          expectedOwnerId == null &&
          ownerId != null &&
          localAssetRows.isNotEmpty &&
          sameClientIds(
            (await select(assets).get()).map((row) => row.clientId),
            rawAssets,
          ) &&
          sameClientIds(
            (await select(holdings).get()).map((row) => row.clientId),
            rawHoldings,
          ) &&
          sameClientIds(
            (await select(cashAccounts).get()).map((row) => row.clientId),
            rawCashAccounts,
          ) &&
          sameClientIds(
            (await select(transactionEvents).get()).map((row) => row.clientId),
            rawTransactionEvents,
          ) &&
          sameClientIds(
            (await select(transactionLines).get()).map((row) => row.clientId),
            rawTransactionLines,
          );
      if (requireOwnerlessMatch &&
          expectedOwnerId == null &&
          !preserveOwnerlessReviews &&
          await hasLocalCoreData()) {
        throw StateError('소유자를 확인할 수 없는 로컬 데이터입니다.');
      }
      if (ownerId != null && expectedOwnerId != ownerId) {
        if (!preserveOwnerlessReviews) {
          await _archiveReviewsBeforeReplacement(await localDataOwner());
          await delete(dailyInvestmentReviews).go();
        }
        await clearStockQuotes();
        await delete(companyNewsCaches).go();
        await delete(marketNewsCaches).go();
        if (await _tableExists('portfolio_diagnosis_caches')) {
          await customStatement('DELETE FROM portfolio_diagnosis_caches');
        }
        if (await _tableExists('snapshot_notes')) {
          await customStatement('DELETE FROM snapshot_notes');
        }
        if (await _tableExists('daily_portfolio_snapshot_cash_accounts')) {
          await customStatement(
            'DELETE FROM daily_portfolio_snapshot_cash_accounts',
          );
        }
        await delete(dailyPortfolioSnapshotHoldingItems).go();
        await delete(dailyPortfolioSnapshotItems).go();
        await delete(dailyPortfolioSnapshots).go();
        await delete(exchangeRates).go();
      }
      await delete(portfolioDailyReturns).go();
      await delete(assetAllocationTargets).go();
      await delete(transactionLines).go();
      await delete(transactionEvents).go();
      await delete(cashTransactions).go();
      await delete(transactions).go();
      await delete(cashAccounts).go();
      await delete(holdings).go();
      final pendingClosures = {
        for (final asset in await select(assets).get())
          if (asset.clientId != null &&
              asset.pendingClosed != null &&
              (ownerId == null ||
                  ownerId == expectedOwnerId ||
                  preserveOwnerlessReviews))
            asset.clientId: asset.pendingClosed,
      };
      await delete(assets).go();

      final assetIdByClientId = <String, int>{};
      for (final row in rawAssets) {
        final clientId = _nullableString(row['client_id']);
        final insertedId = await into(assets).insert(
          AssetsCompanion.insert(
            clientId: Value(clientId),
            lastModifiedAt: Value(_nullableString(row['last_modified_at'])),
            deletedAt: Value(_nullableString(row['deleted_at'])),
            closedAt: Value(_nullableString(row['closed_at'])),
            pendingClosed: Value(pendingClosures[clientId]),
            assetType: Value(_stringValue(row['asset_type'], '주식')),
            title: _stringValue(row['title'], ''),
            alias: Value(_stringValue(row['alias'], '')),
            hidden: Value(localAssetHiddenByClientId[clientId] ?? false),
            currencyCode: Value(_stringValue(row['currency_code'], 'KRW')),
            value: _stringValue(row['value'], ''),
            change: _stringValue(row['change'], ''),
            iconCodePoint: _intValue(row['icon_code_point']),
            quantityLabel: _stringValue(row['quantity_label'], ''),
            quantityValue: _stringValue(row['quantity_value'], ''),
            averageLabel: _stringValue(row['average_label'], ''),
            averageValue: _stringValue(row['average_value'], ''),
            note: _stringValue(row['note'], ''),
            sortOrder: _intValue(row['sort_order']),
          ),
        );
        if (clientId != null && clientId.isNotEmpty) {
          assetIdByClientId[clientId] = insertedId;
        }
      }
      for (final entry in localTargetRatioByAssetClientId.entries) {
        final assetId = assetIdByClientId[entry.key];
        if (assetId == null) {
          continue;
        }
        await into(assetAllocationTargets).insert(
          AssetAllocationTargetsCompanion.insert(
            assetId: assetId,
            targetRatio: entry.value,
          ),
        );
      }

      final holdingIdByClientId = <String, int>{};
      for (final row in rawHoldings) {
        final assetClientId = _nullableString(row['asset_client_id']);
        final assetId = assetClientId == null
            ? null
            : assetIdByClientId[assetClientId];
        if (assetId == null) {
          continue;
        }

        final clientId = _nullableString(row['client_id']);
        final localHolding = localHoldingByClientId[clientId];
        final insertedId = await into(holdings).insert(
          HoldingsCompanion.insert(
            assetId: assetId,
            instrumentAssetType: Value(
              _nullableString(row['instrument_asset_type']) ??
                  (expectedOwnerId == ownerId || preserveOwnerlessReviews
                      ? localHolding?.instrumentAssetType
                      : null),
            ),
            clientId: Value(clientId),
            lastModifiedAt: Value(_nullableString(row['last_modified_at'])),
            hidden: Value(localHolding?.hidden ?? false),
            currencyCode: Value(_stringValue(row['currency_code'], 'KRW')),
            marketUpdatedAt: Value(_nullableString(row['market_updated_at'])),
            exchangeCode: Value(_stringValue(row['exchange_code'], '')),
            name: _stringValue(row['name'], ''),
            symbol: _stringValue(row['symbol'], ''),
            quantity: _doubleValue(row['quantity']),
            averagePrice: _doubleValue(row['average_price']),
            averagePriceSource: Value(
              _doubleValue(row['average_price_source']),
            ),
            averagePriceKrw: Value(
              _doubleValue(
                row['average_price_krw'],
                _doubleValue(row['average_price']),
              ),
            ),
            averagePurchaseFxRate: Value(
              _doubleValue(row['average_purchase_fx_rate'], 1),
            ),
            costBasisKrw: Value(_doubleValue(row['cost_basis_krw'])),
            currentPrice: _doubleValue(row['current_price']),
            note: _stringValue(row['note'], ''),
            sortOrder: _intValue(row['sort_order']),
          ),
        );
        if (clientId != null && clientId.isNotEmpty) {
          holdingIdByClientId[clientId] = insertedId;
        }
      }

      for (final row in rawTransactions) {
        final assetClientId = _nullableString(row['asset_client_id']);
        final holdingClientId = _nullableString(row['holding_client_id']);
        final assetId = assetClientId == null
            ? null
            : assetIdByClientId[assetClientId];
        final holdingId = holdingClientId == null
            ? null
            : holdingIdByClientId[holdingClientId];

        final clientId = _nullableString(row['client_id']);
        await into(transactions).insert(
          TransactionsCompanion.insert(
            assetId: Value(assetId),
            holdingId: Value(holdingId),
            clientId: Value(clientId),
            date: _stringValue(row['date'], ''),
            type: _stringValue(row['type'], ''),
            name: _stringValue(row['name'], ''),
            amount: _stringValue(row['amount'], ''),
            quantity: _stringValue(row['quantity'], ''),
            unitPrice: Value(_doubleValue(row['unit_price'])),
            quantityValue: Value(_doubleValue(row['quantity_value'])),
            grossAmount: Value(_doubleValue(row['gross_amount'])),
            cashFlowAmount: Value(_doubleValue(row['cash_flow_amount'])),
            realizedProfitAmount: Value(
              _doubleValue(row['realized_profit_amount']),
            ),
            sortOrder: _intValue(row['sort_order']),
          ),
        );
      }

      final cashAccountIdByClientId = <String, int>{};
      for (final row in rawCashAccounts) {
        final assetClientId = _nullableString(row['asset_client_id']);
        final assetId = assetClientId == null
            ? null
            : assetIdByClientId[assetClientId];
        if (assetId == null) {
          continue;
        }

        final clientId = _nullableString(row['client_id']);
        final insertedId = await into(cashAccounts).insert(
          CashAccountsCompanion.insert(
            assetId: assetId,
            clientId: Value(clientId),
            lastModifiedAt: Value(_nullableString(row['last_modified_at'])),
            hidden: Value(localCashAccountHiddenByClientId[clientId] ?? false),
            currencyCode: Value(_stringValue(row['currency_code'], 'KRW')),
            name: _stringValue(row['name'], ''),
            baseBalance: Value(_doubleValue(row['base_balance'])),
            balance: Value(_doubleValue(row['balance'])),
            note: Value(_stringValue(row['note'], '')),
            sortOrder: Value(_intValue(row['sort_order'])),
          ),
        );
        if (clientId != null && clientId.isNotEmpty) {
          cashAccountIdByClientId[clientId] = insertedId;
        }
      }

      final cashTransactionIdByClientId = <String, int>{};
      final pendingCashTransactionLinks = <int, String>{};
      for (final row in rawCashTransactions) {
        final assetClientId = _nullableString(row['asset_client_id']);
        final cashAccountClientId = _nullableString(
          row['cash_account_client_id'],
        );
        final linkedTransactionClientId = _nullableString(
          row['linked_transaction_client_id'],
        );
        final assetId = assetClientId == null
            ? null
            : assetIdByClientId[assetClientId];
        final cashAccountId = cashAccountClientId == null
            ? null
            : cashAccountIdByClientId[cashAccountClientId];
        if (assetId == null || cashAccountId == null) {
          continue;
        }

        final clientId = _nullableString(row['client_id']);
        final insertedId = await into(cashTransactions).insert(
          CashTransactionsCompanion.insert(
            assetId: assetId,
            cashAccountId: cashAccountId,
            clientId: Value(clientId),
            date: _stringValue(row['date'], ''),
            type: _stringValue(row['type'], ''),
            name: _stringValue(row['name'], ''),
            amount: _stringValue(row['amount'], ''),
            amountValue: Value(_doubleValue(row['amount_value'])),
            cashFlowAmount: Value(_doubleValue(row['cash_flow_amount'])),
            sortOrder: Value(_intValue(row['sort_order'])),
          ),
        );
        if (clientId != null && clientId.isNotEmpty) {
          cashTransactionIdByClientId[clientId] = insertedId;
        }
        if (linkedTransactionClientId != null &&
            linkedTransactionClientId.isNotEmpty) {
          pendingCashTransactionLinks[insertedId] = linkedTransactionClientId;
        }
      }

      for (final entry in pendingCashTransactionLinks.entries) {
        final linkedId = cashTransactionIdByClientId[entry.value];
        if (linkedId == null) continue;
        await (update(
          cashTransactions,
        )..where((table) => table.id.equals(entry.key))).write(
          CashTransactionsCompanion(linkedTransactionId: Value(linkedId)),
        );
      }

      final transactionEventIdByClientId = <String, int>{};
      for (final row in rawTransactionEvents) {
        final clientId = _nullableString(row['client_id']);
        final insertedId = await into(transactionEvents).insert(
          TransactionEventsCompanion.insert(
            clientId: Value(clientId),
            lastModifiedAt: Value(_nullableString(row['last_modified_at'])),
            occurredAt: _stringValue(row['occurred_at'], ''),
            kind: _stringValue(row['kind'], 'adjustment'),
            relatedMoveClientId: Value(_nullableString(row['related_move_client_id'])),
            title: Value(_stringValue(row['title'], '')),
            memo: Value(_stringValue(row['memo'], '')),
            source: Value(_stringValue(row['source'], 'manual')),
            flowCategory: Value(
              TransactionFlowCategory.normalize(
                _nullableString(row['flow_category']),
              ),
            ),
            legacySourceTable: Value(
              _nullableString(row['legacy_source_table']),
            ),
            legacySourceId: Value(
              row['legacy_source_id'] == null
                  ? null
                  : _intValue(row['legacy_source_id']),
            ),
            sortOrder: Value(_intValue(row['sort_order'])),
          ),
        );
        if (clientId != null && clientId.isNotEmpty) {
          transactionEventIdByClientId[clientId] = insertedId;
        }
      }

      for (final row in rawTransactionLines) {
        final eventClientId = _nullableString(row['event_client_id']);
        final assetClientId = _nullableString(row['asset_client_id']);
        final holdingClientId = _nullableString(row['holding_client_id']);
        final cashAccountClientId = _nullableString(
          row['cash_account_client_id'],
        );
        final eventId = eventClientId == null
            ? null
            : transactionEventIdByClientId[eventClientId];
        final assetId = assetClientId == null
            ? null
            : assetIdByClientId[assetClientId];
        final holdingId = holdingClientId == null
            ? null
            : holdingIdByClientId[holdingClientId];
        final cashAccountId = cashAccountClientId == null
            ? null
            : cashAccountIdByClientId[cashAccountClientId];
        if (eventId == null) continue;

        await into(transactionLines).insert(
          TransactionLinesCompanion.insert(
            eventId: eventId,
            assetId: Value(assetId),
            holdingId: Value(holdingId),
            cashAccountId: Value(cashAccountId),
            clientId: Value(_nullableString(row['client_id'])),
            lastModifiedAt: Value(_nullableString(row['last_modified_at'])),
            legacySourceTable: Value(
              _nullableString(row['legacy_source_table']),
            ),
            legacySourceId: Value(
              row['legacy_source_id'] == null
                  ? null
                  : _intValue(row['legacy_source_id']),
            ),
            action: _stringValue(row['action'], 'adjustment'),
            currencyCode: Value(_stringValue(row['currency_code'], 'KRW')),
            quantityDelta: Value(_doubleValue(row['quantity_delta'])),
            cashDelta: Value(_doubleValue(row['cash_delta'])),
            unitPrice: Value(_doubleValue(row['unit_price'])),
            grossAmount: Value(_doubleValue(row['gross_amount'])),
            feeAmount: Value(_doubleValue(row['fee_amount'])),
            taxAmount: Value(_doubleValue(row['tax_amount'])),
            costBasisDelta: Value(_doubleValue(row['cost_basis_delta'])),
            costBasisSourceDelta: Value(
              _doubleValue(row['cost_basis_source_delta']),
            ),
            realizedPnl: Value(_doubleValue(row['realized_pnl'])),
            realizedPnlSource: Value(
              _stringValue(row['realized_pnl_source'], 'auto'),
            ),
            fxRate: Value(
              row['fx_rate'] == null ? null : _doubleValue(row['fx_rate']),
            ),
            sortOrder: Value(_intValue(row['sort_order'])),
          ),
        );
      }
      await _normalizeLedgerTransactionNames();
      // Core replacement assigns fresh numeric IDs. Cached snapshot dates are
      // no longer reimported on every pull, so relink their stable client IDs.
      for (final (table, field, source, missing) in [
        ('daily_portfolio_snapshot_items', 'asset', 'assets', '-1'),
        ('daily_portfolio_snapshot_holding_items', 'asset', 'assets', 'NULL'),
        ('daily_portfolio_snapshot_holding_items', 'holding', 'holdings', 'NULL'),
        ('daily_portfolio_snapshot_cash_accounts', 'asset', 'assets', 'NULL'),
        ('daily_portfolio_snapshot_cash_accounts', 'cash_account', 'cash_accounts', 'NULL'),
      ]) {
        final lookup = 'COALESCE((SELECT id FROM $source WHERE '
            'client_id = $table.${field}_client_id), $missing)';
        await customStatement(
          'UPDATE $table SET ${field}_id = $lookup WHERE ${field}_client_id IS NOT NULL '
          'AND ${field}_id IS NOT $lookup',
        );
      }
      if (canApply != null && !canApply()) {
        throw StateError('계정이 변경되어 서버 데이터를 적용하지 않았습니다.');
      }
      if (ownerId != null) {
        await assignLocalDataOwner(ownerId);
        await _restoreAccountReviewArchive(ownerId);
      }
    });

    // Remote payloads already carry calculation-ready state tables and
    // normalized ledger lines. Replaying legacy transaction tables here can
    // overwrite the just-imported server balances with old local semantics.
    if (rawTransactionEvents.isNotEmpty && rawTransactionLines.isNotEmpty) {
      final holdingRows = await select(holdings).get();
      for (final holding in holdingRows) {
        await _recalculateHoldingFromLedgerLines(holding.id, markDirty: false);
      }
      final cashAccountRows = await select(cashAccounts).get();
      for (final account in cashAccountRows) {
        await _recalculateCashAccountFromLedgerLines(
          account.id,
          markDirty: false,
        );
      }
    }
  }

  String _stringValue(Object? value, String fallback) {
    if (value == null) {
      return fallback;
    }
    final result = '$value';
    return result.isEmpty ? fallback : result;
  }

  String? _nullableString(Object? value) {
    if (value == null) {
      return null;
    }
    final result = '$value'.trim();
    return result.isEmpty ? null : result;
  }

  int _intValue(Object? value, [int fallback = 0]) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse('$value') ?? fallback;
  }

  double _doubleValue(Object? value, [double fallback = 0]) {
    if (value is double) {
      return value;
    }
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse('$value') ?? fallback;
  }

  Future<bool> _tableExists(String tableName) async {
    final row = await customSelect(
      'SELECT name FROM sqlite_master WHERE type = ? AND name = ? LIMIT 1',
      variables: [Variable.withString('table'), Variable.withString(tableName)],
    ).getSingleOrNull();

    return row != null;
  }

  Future<bool> _columnExists(String tableName, String columnName) async {
    final rows = await customSelect('PRAGMA table_info($tableName)').get();
    return rows.any((row) => row.data['name'] == columnName);
  }

  Future<void> _backfillAllClientIds() async {
    await _backfillClientIdsForTable('assets');
    await _backfillClientIdsForTable('holdings');
    await _backfillClientIdsForTable('transactions');
    await _backfillClientIdsForTable('cash_accounts');
    await _backfillClientIdsForTable('cash_transactions');
    await _backfillClientIdsForTable('transaction_events');
    await _backfillClientIdsForTable('transaction_lines');
  }

  Future<void> _backfillClientIdsForTable(String tableName) async {
    if (!await _tableExists(tableName) ||
        !await _columnExists(tableName, 'client_id')) {
      return;
    }

    final rows = await customSelect(
      "SELECT id FROM $tableName WHERE client_id IS NULL OR client_id = ''",
    ).get();

    for (final row in rows) {
      final id = row.read<int>('id');
      await customStatement(
        'UPDATE $tableName SET client_id = ? WHERE id = ?',
        [_uuid.v4(), id],
      );
    }
  }

  Future<void> _createCurrentTablesIfNeeded() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS daily_portfolio_snapshots (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        snapshot_date TEXT NOT NULL,
        total_purchase_amount REAL NOT NULL,
        total_valuation_amount REAL NOT NULL,
        profit_amount REAL NOT NULL,
        profit_rate REAL NOT NULL,
        exchange_rate REAL NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL
      )
    ''');
    if (!await _columnExists('daily_portfolio_snapshots', 'exchange_rate')) {
      await customStatement(
        'ALTER TABLE daily_portfolio_snapshots ADD COLUMN exchange_rate REAL NOT NULL DEFAULT 1',
      );
    }
    if (!await _columnExists('daily_portfolio_snapshots', 'sync_revision')) {
      await customStatement(
        'ALTER TABLE daily_portfolio_snapshots ADD COLUMN sync_revision TEXT',
      );
    }
    await customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS daily_portfolio_snapshots_date_unique '
      'ON daily_portfolio_snapshots(snapshot_date)',
    );

    await customStatement('''
      CREATE TABLE IF NOT EXISTS daily_portfolio_snapshot_items (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        snapshot_id INTEGER NOT NULL REFERENCES daily_portfolio_snapshots(id),
        asset_id INTEGER NOT NULL REFERENCES assets(id),
        asset_client_id TEXT,
        asset_title TEXT NOT NULL,
        total_purchase_amount REAL NOT NULL,
        total_valuation_amount REAL NOT NULL,
        profit_amount REAL NOT NULL,
        profit_rate REAL NOT NULL,
        holding_count INTEGER NOT NULL
      )
    ''');
    if (!await _columnExists(
      'daily_portfolio_snapshot_items',
      'asset_client_id',
    )) {
      await customStatement(
        'ALTER TABLE daily_portfolio_snapshot_items ADD COLUMN asset_client_id TEXT',
      );
    }

    await customStatement('''
      CREATE TABLE IF NOT EXISTS snapshot_notes (
        snapshot_date TEXT NOT NULL PRIMARY KEY,
        note TEXT NOT NULL DEFAULT '',
        dirty INTEGER NOT NULL DEFAULT 0,
        last_modified_at TEXT
      )
    ''');
    if (!await _columnExists('snapshot_notes', 'dirty')) {
      await customStatement(
        'ALTER TABLE snapshot_notes ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!await _columnExists('snapshot_notes', 'last_modified_at')) {
      await customStatement(
        'ALTER TABLE snapshot_notes ADD COLUMN last_modified_at TEXT',
      );
    }

    await customStatement('''
      CREATE TABLE IF NOT EXISTS daily_portfolio_snapshot_holding_items (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        snapshot_id INTEGER NOT NULL REFERENCES daily_portfolio_snapshots(id),
        asset_id INTEGER,
        asset_client_id TEXT,
        asset_title TEXT NOT NULL,
        holding_id INTEGER,
        holding_client_id TEXT,
        holding_name TEXT NOT NULL,
        holding_symbol TEXT NOT NULL,
        currency_code TEXT NOT NULL,
        quantity REAL NOT NULL,
        total_purchase_amount REAL NOT NULL,
        total_valuation_amount REAL NOT NULL,
        profit_amount REAL NOT NULL,
        profit_rate REAL NOT NULL
      )
    ''');
    if (!await _columnExists(
      'daily_portfolio_snapshot_holding_items',
      'asset_client_id',
    )) {
      await customStatement(
        'ALTER TABLE daily_portfolio_snapshot_holding_items ADD COLUMN asset_client_id TEXT',
      );
    }
    if (!await _columnExists(
      'daily_portfolio_snapshot_holding_items',
      'holding_client_id',
    )) {
      await customStatement(
        'ALTER TABLE daily_portfolio_snapshot_holding_items ADD COLUMN holding_client_id TEXT',
      );
    }

    await customStatement('''
      CREATE TABLE IF NOT EXISTS daily_portfolio_snapshot_cash_accounts (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        snapshot_id INTEGER NOT NULL REFERENCES daily_portfolio_snapshots(id),
        asset_id INTEGER,
        asset_client_id TEXT,
        asset_title TEXT NOT NULL,
        cash_account_id INTEGER,
        cash_account_client_id TEXT,
        cash_account_name TEXT NOT NULL,
        currency_code TEXT NOT NULL,
        balance REAL NOT NULL,
        note TEXT NOT NULL DEFAULT ''
      )
    ''');
    if (!await _columnExists(
      'daily_portfolio_snapshot_cash_accounts',
      'asset_client_id',
    )) {
      await customStatement(
        'ALTER TABLE daily_portfolio_snapshot_cash_accounts ADD COLUMN asset_client_id TEXT',
      );
    }
    if (!await _columnExists(
      'daily_portfolio_snapshot_cash_accounts',
      'cash_account_client_id',
    )) {
      await customStatement(
        'ALTER TABLE daily_portfolio_snapshot_cash_accounts ADD COLUMN cash_account_client_id TEXT',
      );
    }

    await customStatement('''
      CREATE TABLE IF NOT EXISTS asset_allocation_targets (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        asset_id INTEGER NOT NULL UNIQUE REFERENCES assets(id),
        target_ratio REAL NOT NULL
      )
    ''');

    await customStatement('''
      CREATE TABLE IF NOT EXISTS exchange_rates (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        currency_pair TEXT NOT NULL,
        rate REAL NOT NULL,
        recorded_at TEXT NOT NULL,
        source TEXT NOT NULL DEFAULT 'manual'
      )
    ''');

    await _ensureLedgerTables();
  }

  Future<void> _ensureSeedExchangeRateIfEmpty() async {
    if (!await _tableExists('exchange_rates')) return;

    final row = await customSelect(
      'SELECT COUNT(*) AS count FROM exchange_rates',
    ).getSingle();
    final count = row.read<int>('count');
    if (count > 0) return;

    await into(exchangeRates).insert(
      ExchangeRatesCompanion.insert(
        currencyPair: 'USD/KRW',
        rate: 1501.24,
        recordedAt: '2025-03-20T09:00:00',
        source: const Value('seed'),
      ),
    );
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final directory = await getApplicationDocumentsDirectory();
    final file = File(p.join(directory.path, 'moneyfy.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
