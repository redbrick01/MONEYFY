import 'support/mock_market_adapter.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:drift/native.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/analysis/services/benchmark_price_service.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';

void main() {
  test(
    'automatic price reads share each slot and manual reads bypass it',
    () async {
      var now = DateTime.utc(2026, 11, 30, 0, 1);
      final cache = StoredPriceReads(now: () => now);
      var requests = 0;
      Future<List<Map<String, dynamic>>> read({bool automatic = true}) =>
          cache.read(
            'owner',
            allowCached: automatic,
            fetch: (previous) async {
              if (!automatic) expect(previous, isNull);
              if (requests == 2) expect(previous?.revision, '2');
              return (
                revision: '${++requests}',
                prices: [
                  {'version': requests},
                ],
              );
            },
          );

      for (var minute = 1; minute <= 4; minute++) {
        now = DateTime.utc(2026, 11, 30, 0, minute);
        expect((await read()).single['version'], 1);
      }
      expect((await read(automatic: false)).single['version'], 2);
      expect((await read()).single['version'], 2);
      now = DateTime.utc(2026, 11, 30, 0, 5);
      expect((await read()).single['version'], 3);
      cache.clear();
      expect((await read()).single['version'], 4);
    },
  );

  test(
    'overlapping price reads stay with their owner and failures can retry',
    () async {
      final cache = StoredPriceReads(now: () => DateTime.utc(2026));
      final pending = Completer<StoredPriceSnapshot>();
      final first = cache.read(
        'A',
        allowCached: true,
        fetch: (_) => pending.future,
      );
      final joined = cache.read(
        'A',
        allowCached: false,
        fetch: (_) => throw StateError('duplicate'),
      );
      final b = await cache.read(
        'B',
        allowCached: true,
        fetch: (_) async => (
          revision: null,
          prices: [
            {'owner': 'B'},
          ],
        ),
      );
      pending.complete((
        revision: null,
        prices: [
          {'owner': 'A'},
        ],
      ));
      expect(await first, await joined);
      expect(
        await cache.read(
          'B',
          allowCached: true,
          fetch: (_) => throw StateError('duplicate'),
        ),
        b,
      );
      await expectLater(
        cache.read(
          'B',
          allowCached: false,
          fetch: (_) async => throw StateError('failed'),
        ),
        throwsStateError,
      );
      expect(
        await cache.read(
          'B',
          allowCached: true,
          fetch: (_) async =>
              (revision: null, prices: <Map<String, dynamic>>[]),
        ),
        isEmpty,
      );
    },
  );

  HoldingItem holding({
    required String assetType,
    required String symbol,
    String assetTitle = '테스트 자산',
    String currencyCode = 'KRW',
    String exchangeCode = '',
    double currentPrice = 1000,
  }) {
    return HoldingItem(
      assetTitle: assetTitle,
      assetType: assetType,
      currencyCode: currencyCode,
      exchangeCode: exchangeCode,
      name: assetTitle,
      symbol: symbol,
      quantity: 1,
      averagePrice: 900,
      currentPrice: currentPrice,
      note: '',
      transactions: const [],
    );
  }

  http.Response jsonResponse(
    Map<String, Object?> body, {
    int statusCode = 200,
  }) {
    return http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      statusCode,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );
  }

  test(
    'KIS shares identical reads, isolates exchanges and releases failures',
    () async {
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      final exchanges = <String>[];
      final service = MarketDataService.test(
        kisAppKey: 'test',
        kisAppSecret: 'test',
        adapter: MockMarketAdapter((request) async {
          if (request.method == 'POST') {
            return jsonResponse({'access_token': 'token', 'expires_in': 3600});
          }
          final exchange = request.url.queryParameters['EXCD']!;
          exchanges.add(exchange);
          if (exchange == 'NAS' && !pending.isCompleted) {
            if (!started.isCompleted) started.complete();
            return pending.future;
          }
          return jsonResponse({
            'rt_cd': '0',
            'output': {'last': '123'},
          });
        }),
      );
      final nas = holding(
        assetType: '주식',
        symbol: 'ABC',
        currencyCode: 'USD',
        exchangeCode: 'NAS',
      );
      final nys = holding(
        assetType: '주식',
        symbol: 'ABC',
        currencyCode: 'USD',
        exchangeCode: 'NYS',
      );
      final first = service.fetchSnapshot(nas);
      await started.future;
      final duplicate = service.fetchSnapshot(nas);
      expect((await service.fetchSnapshot(nys)).currentPriceValue, 123);
      pending.complete(http.Response('error', 500));
      final failed = await Future.wait([first, duplicate]);
      expect(failed.every((quote) => quote.isFallback), isTrue);
      expect(exchanges, ['NAS', 'NYS']);
      expect((await service.fetchSnapshot(nas)).currentPriceValue, 123);
      expect(exchanges, ['NAS', 'NYS', 'NAS']);
    },
  );

  group('Coinone ticker API', () {
    test('shares concurrent quotes but refreshes after completion', () async {
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      var calls = 0;
      final service = MarketDataService.test(
        adapter: MockMarketAdapter((_) async {
          calls++;
          if (!started.isCompleted) started.complete();
          if (!pending.isCompleted) return pending.future;
          return jsonResponse({
            'tickers': [
              {'last': '200'},
            ],
          });
        }),
      );
      final preview = holding(assetType: '코인', symbol: 'btc', assetTitle: '검색');
      final detail = holding(
        assetType: '코인',
        symbol: 'BTC',
        assetTitle: '보유 종목',
      );
      final first = service.fetchSnapshot(preview);
      await started.future;
      final second = service.fetchSnapshot(detail);
      pending.complete(
        jsonResponse({
          'tickers': [
            {'last': '100'},
          ],
        }),
      );
      final quotes = await Future.wait([first, second]);
      expect(calls, 1);
      expect(quotes.map((q) => q.currentPriceValue), [100, 100]);
      expect(quotes.map((q) => q.marketName), ['검색', '보유 종목']);
      expect((await service.fetchSnapshot(detail)).currentPriceValue, 200);
      expect(calls, 2);
    });

    test('parses ticker, order book, and volume fields', () async {
      Uri? requestedUri;
      final service = MarketDataService.test(
        coinTickerUrlTemplate:
            'https://coinone.test/public/v2/ticker_utc_new/{quote}/{symbol}?additional_data=true',
        adapter: MockMarketAdapter((request) async {
          requestedUri = request.url;
          return jsonResponse({
            'result': 'success',
            'tickers': [
              {
                'quote_currency': 'KRW',
                'target_currency': 'BTC',
                'last': '96000000',
                'yesterday_last': '95000000',
                'first': '95100000',
                'high': '97000000',
                'low': '94000000',
                'target_volume': '12.345',
                'quote_volume': '1180000000',
                'best_asks': [
                  {'price': '96010000', 'qty': '0.25'},
                ],
                'best_bids': [
                  {'price': '95990000', 'qty': '0.5'},
                ],
              },
            ],
          });
        }),
      );

      final snapshot = await service.fetchSnapshot(
        holding(assetType: '코인', assetTitle: '비트코인', symbol: 'btc'),
      );

      expect(
        requestedUri.toString(),
        'https://coinone.test/public/v2/ticker_utc_new/KRW/BTC?additional_data=true',
      );
      expect(snapshot.currentPriceValue, 96000000);
      expect(snapshot.currentPrice, '₩96,000,000');
      expect(snapshot.previousClose, '₩95,000,000');
      expect(snapshot.dayChange, '+₩1,000,000');
      expect(snapshot.dayChangeRate, '+1.05%');
      expect(snapshot.quoteVolume24h, '₩1,180,000,000');
      expect(snapshot.targetVolume24h, '12.35');
      expect(snapshot.bestAskPrice, '₩96,010,000');
      expect(snapshot.bestBidQty, '0.50');
      expect(snapshot.quoteCurrency, 'KRW');
      expect(snapshot.targetCurrency, 'BTC');
    });

    test('falls back when Coinone returns no tickers', () async {
      final service = MarketDataService.test(
        adapter: MockMarketAdapter((_) async => jsonResponse({'tickers': []})),
      );
      final fallbackHolding = holding(
        assetType: '코인',
        symbol: 'ETH',
        currentPrice: 4200000,
      );

      final snapshot = await service.fetchSnapshot(fallbackHolding);

      expect(snapshot.currentPriceValue, fallbackHolding.currentPrice);
      expect(snapshot.targetCurrency, 'ETH');
      expect(snapshot.bestAskPrice, '-');
    });
  });

  group('Benchmark price API', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'fetches and persists missing SP500 prices from Yahoo chart',
      () async {
        Uri? requestedUri;
        final service = BenchmarkPriceService.test(
          database: db,
          yahooChartBaseUrl: 'https://yahoo.test',
          client: MockClient((request) async {
            requestedUri = request.url;
            expect(request.headers['user-agent'], 'Mozilla/5.0');
            return jsonResponse({
              'chart': {
                'result': [
                  {
                    'timestamp': [1777593600, 1777680000],
                    'indicators': {
                      'quote': [
                        {
                          'close': [100, 102],
                        },
                      ],
                    },
                  },
                ],
              },
            });
          }),
        );

        final saved = await service.ensureBenchmarkPrices(
          benchmarkCode: 'SP500',
          from: '2026-05-01',
          to: '2026-05-31',
        );
        final prices = await db.fetchBenchmarkPrices(benchmarkCode: 'SP500');

        expect(saved, 2);
        expect(requestedUri?.host, 'yahoo.test');
        expect(requestedUri?.pathSegments, ['v8', 'finance', 'chart', '^GSPC']);
        expect(requestedUri?.queryParameters['interval'], '1d');
        expect(requestedUri?.queryParameters['events'], 'history');
        expect(prices.map((price) => price.priceDate), [
          '2026-05-01',
          '2026-05-02',
        ]);
        expect(prices.first.closePrice, 100);
        expect(prices.first.currencyCode, 'POINTS');
        expect(prices.first.source, 'yahoo');
      },
    );

    test('uses cache when boundary prices already exist', () async {
      var requestCount = 0;
      await db.saveBenchmarkPrice(
        benchmarkCode: 'SP500',
        priceDate: '2026-05-01',
        closePrice: 100,
        currencyCode: 'POINTS',
      );
      await db.saveBenchmarkPrice(
        benchmarkCode: 'SP500',
        priceDate: '2026-05-29',
        closePrice: 110,
        currencyCode: 'POINTS',
      );
      final service = BenchmarkPriceService.test(
        database: db,
        yahooChartBaseUrl: 'https://yahoo.test',
        client: MockClient((_) async {
          requestCount += 1;
          return http.Response('', 500);
        }),
      );

      final saved = await service.ensureBenchmarkPrices(
        benchmarkCode: 'SP500',
        from: '2026-05-01',
        to: '2026-05-31',
      );

      expect(saved, 0);
      expect(requestCount, 0);
    });

    test(
      'Thanksgiving uses the cached previous close on either boundary',
      () async {
        var requests = 0;
        final service = BenchmarkPriceService.test(
          database: db,
          client: MockClient((_) async {
            requests++;
            return http.Response('', 503);
          }),
        );
        Future<void> close(String date, double price) => db.saveBenchmarkPrice(
          benchmarkCode: 'SP500',
          priceDate: date,
          closePrice: price,
          currencyCode: 'POINTS',
        );
        Future<BenchmarkPeriodComparisonResult?> compare(
          String from,
          String to,
        ) => service.compareObservedPeriod(
          benchmarkCode: 'SP500',
          from: from,
          to: to,
          portfolioReturn: .1,
        );
        await close('2026-11-24', 100);
        await close('2026-11-25', 110);
        final holiday = await compare('2026-11-24', '2026-11-26');
        expect(holiday!.benchmarkEndDate, '2026-11-25');
        expect(holiday.excessReturn, closeTo(0, 1e-12));
        expect(requests, 0);
        expect(await compare('2026-11-26', '2026-11-27'), isNull);
        expect(requests, 1);
        await close('2026-11-27', 115);
        final weekend = await compare('2026-11-26', '2026-11-29');
        expect(weekend!.benchmarkStartDate, '2026-11-25');
        expect(weekend.benchmarkEndDate, '2026-11-27');
        expect(requests, 1);
      },
    );

    test('compares matching closes and refetches a stale period end', () async {
      var requests = 0;
      final service = BenchmarkPriceService.test(
        database: db,
        client: MockClient((_) async {
          requests++;
          return http.Response('', 500);
        }),
      );
      for (final entry in {'2026-05-04': 100.0, '2026-05-05': 110.0}.entries) {
        await db.saveBenchmarkPrice(
          benchmarkCode: 'SP500',
          priceDate: entry.key,
          closePrice: entry.value,
          currencyCode: 'POINTS',
        );
      }
      final aligned = await service.compareObservedPeriod(
        benchmarkCode: 'SP500',
        from: '2026-05-04',
        to: '2026-05-05',
        portfolioReturn: .1,
      );
      expect(aligned!.excessReturn, closeTo(0, 1e-12));
      expect(requests, 0);
      final stale = await service.compareObservedPeriod(
        benchmarkCode: 'SP500',
        from: '2026-05-04',
        to: '2026-05-29',
        portfolioReturn: .1,
      );
      expect(requests, 1);
      expect(stale, isNull);
    });

    test(
      'a short provider response cannot stand in for a missing weekday close',
      () async {
        final service = BenchmarkPriceService.test(
          database: db,
          client: MockClient((_) async {
            return jsonResponse({
              'chart': {
                'result': [
                  {
                    'timestamp': [1777852800, 1777939200],
                    'indicators': {
                      'quote': [
                        {
                          'close': [100, 110],
                        },
                      ],
                    },
                  },
                ],
              },
            });
          }),
        );
        expect(
          await service.compareObservedPeriod(
            benchmarkCode: 'SP500',
            from: '2026-05-04',
            to: '2026-05-06',
            portfolioReturn: .1,
          ),
          isNull,
        );
      },
    );

    test('treats API failure as empty fetch result', () async {
      final service = BenchmarkPriceService.test(
        database: db,
        yahooChartBaseUrl: 'https://yahoo.test',
        client: MockClient((_) async => http.Response('not-json', 200)),
      );

      final saved = await service.ensureBenchmarkPrices(
        benchmarkCode: 'SP500',
        from: '2026-05-01',
        to: '2026-05-31',
      );

      expect(saved, 0);
      expect(await db.fetchBenchmarkPrices(benchmarkCode: 'SP500'), isEmpty);
    });

    test(
      'fetches Yahoo IRX and converts it to annual risk-free rate',
      () async {
        Uri? requestedUri;
        final service = BenchmarkPriceService.test(
          database: db,
          yahooChartBaseUrl: 'https://yahoo.test',
          client: MockClient((request) async {
            requestedUri = request.url;
            return jsonResponse({
              'chart': {
                'result': [
                  {
                    'timestamp': [1777593600, 1777680000],
                    'indicators': {
                      'quote': [
                        {
                          'close': [5.20, 5.25],
                        },
                      ],
                    },
                  },
                ],
              },
            });
          }),
        );

        final saved = await service.ensureRiskFreeRates(
          from: '2026-05-01',
          to: '2026-05-31',
        );
        final riskFreeRate = await service.fetchLatestRiskFreeRate(
          to: '2026-05-31',
        );
        final prices = await db.fetchBenchmarkPrices(
          benchmarkCode: BenchmarkPriceService.usTBill13WeekCode,
        );

        expect(saved, 2);
        expect(requestedUri?.pathSegments, ['v8', 'finance', 'chart', '^IRX']);
        expect(prices.first.currencyCode, 'PERCENT');
        expect(prices.first.source, 'yahoo:^IRX');
        expect(riskFreeRate, isNotNull);
        expect(riskFreeRate!.annualRate, closeTo(0.0525, 1e-12));
        expect(riskFreeRate.priceDate, '2026-05-02');
        expect(riskFreeRate.source, 'yahoo:^IRX');
      },
    );
  });

  group('Korea Investment API', () {
    test('falls back without required KIS credentials', () async {
      var requestCount = 0;
      final service = MarketDataService.test(
        adapter: MockMarketAdapter((_) async {
          requestCount += 1;
          return jsonResponse({});
        }),
      );

      final snapshot = await service.fetchSnapshot(
        holding(assetType: '주식', assetTitle: '삼성전자', symbol: '005930'),
      );

      expect(requestCount, 0);
      expect(snapshot.marketName, '삼성전자');
      expect(snapshot.currentPriceValue, 1000);
    });

    test('requests a token and parses domestic stock quotes', () async {
      final requests = <http.BaseRequest>[];
      final service = MarketDataService.test(
        kisBaseUrl: 'https://kis.test',
        kisAppKey: 'app-key',
        kisAppSecret: 'app-secret',
        adapter: MockMarketAdapter((request) async {
          requests.add(request);
          if (request.method == 'POST') {
            expect(request.url.path, '/oauth2/tokenP');
            final body = jsonDecode(request.body) as Map;
            expect(body['grant_type'], 'client_credentials');
            expect(body['appkey'], 'app-key');
            expect(body['appsecret'], 'app-secret');
            return jsonResponse({
              'access_token': 'token-1',
              'expires_in': 3600,
            });
          }

          expect(
            request.url.path,
            '/uapi/domestic-stock/v1/quotations/inquire-price',
          );
          expect(request.url.queryParameters['FID_COND_MRKT_DIV_CODE'], 'J');
          expect(request.url.queryParameters['FID_INPUT_ISCD'], '005930');
          expect(request.headers['authorization'], 'Bearer token-1');
          expect(request.headers['appkey'], 'app-key');
          expect(request.headers['appsecret'], 'app-secret');
          expect(request.headers['tr_id'], 'FHKST01010100');
          return jsonResponse({
            'rt_cd': '0',
            'output': {
              'stck_prpr': '70000',
              'bstp_kor_isnm': '전기전자',
              'prdy_vrss': '500',
              'prdy_vrss_sign': '2',
              'prdy_ctrt': '0.72',
              'stck_prdy_clpr': '69500',
              'stck_oprc': '69600',
              'stck_hgpr': '71000',
              'stck_lwpr': '69000',
              'acml_vol': '1234567',
              'acml_tr_pbmn': '86420000000',
              'per': '12.3',
              'pbr': '1.5',
              'eps': '5200',
              'bps': '45000',
              'w52_hgpr': '80000',
              'w52_lwpr': '60000',
              'hts_frgn_ehrt': '53.123',
            },
          });
        }),
      );

      final snapshot = await service.fetchSnapshot(
        holding(assetType: '주식', assetTitle: '삼성전자', symbol: '005930'),
      );

      expect(requests.map((request) => request.method), ['POST', 'GET']);
      expect(snapshot.currentPriceValue, 70000);
      expect(snapshot.currentPrice, '₩70,000');
      expect(snapshot.dayChange, '+₩500');
      expect(snapshot.dayChangeRate, '+0.72%');
      expect(snapshot.sectorName, '전기전자');
      expect(snapshot.volume, '1,234,567');
      expect(snapshot.foreignHoldRate, '53.12%');
    });

    test('parses overseas stock quotes and exchange codes', () async {
      Map<String, dynamic>? dailySession;
      final service = MarketDataService.test(
        kisBaseUrl: 'https://kis.test',
        kisAppKey: 'app-key',
        kisAppSecret: 'app-secret',
        adapter: MockMarketAdapter((request) async {
          if (request.method == 'POST') {
            return jsonResponse({
              'access_token': 'token-1',
              'expires_in': 3600,
            });
          }

          expect(
            request.url.path,
            '/uapi/overseas-price/v1/quotations/price-detail',
          );
          expect(request.url.queryParameters, {
            'AUTH': '',
            'EXCD': 'NAS',
            'SYMB': 'AAPL',
          });
          expect(request.headers['tr_id'], 'HHDFS76200200');
          return jsonResponse({
            'rt_cd': '0',
            'dailySession': ?dailySession,
            'output': {
              'last': '195.5',
              'base': '190',
              'open': '191',
              'high': '198',
              'low': '189',
              'tvol': '0',
              'tamt': '',
              'pvol': '12345',
              'pamt': '2400000',
              'perx': '31.2',
              'pbrx': '44.5',
              'epsx': '6.28',
              'bpsx': '4.41',
              'h52p': '210',
              'l52p': '150',
            },
          });
        }),
      );

      final apple = holding(
        assetType: '주식',
        assetTitle: '애플',
        symbol: 'AAPL',
        currencyCode: 'USD',
        exchangeCode: 'NAS',
      );
      final snapshot = await service.fetchSnapshot(apple);

      expect(snapshot.marketName, 'NASDAQ');
      expect(snapshot.currentPriceValue, 195.5);
      expect(snapshot.currentPrice, r'$195.50');
      expect(snapshot.dayChange, r'+$5.50');
      expect(snapshot.dayChangeRate, '+2.89%');
      expect(snapshot.previousClose, r'$190');
      expect(snapshot.openPrice, r'$191');
      expect(snapshot.volume, '-');
      expect(snapshot.turnover, '-');
      expect(snapshot.week52High, r'$210');
      expect(snapshot.week52HighValue, 210);
      expect(snapshot.week52LowValue, 150);

      dailySession = {
        'xymd': '20261207',
        'open': '193',
        'high': '197',
        'low': '192',
        'tvol': '1200',
        'tamt': '234000',
      };
      final withDailySession = await service.fetchSnapshot(apple);
      expect(withDailySession.marketSessionDate, DateTime.utc(2026, 12, 7));
      expect(withDailySession.openPrice, r'$193');
      expect(withDailySession.highPrice, r'$197');
      expect(withDailySession.lowPrice, r'$192');
      expect(withDailySession.volume, '1,200');
      expect(withDailySession.turnover, r'$234000');
      expect(withDailySession.currentPrice, snapshot.currentPrice);
      expect(withDailySession.previousClose, snapshot.previousClose);
    });

    test(
      'repairs a missing US exchange only for a matching KIS identifier',
      () async {
        final exchanges = <String>[];
        final service = MarketDataService.test(
          kisAppKey: 'key',
          kisAppSecret: 'secret',
          adapter: MockMarketAdapter((request) async {
            if (request.method == 'POST') {
              return jsonResponse({
                'access_token': 'token',
                'expires_in': 3600,
              });
            }
            final exchange = request.url.queryParameters['EXCD']!;
            exchanges.add(exchange);
            return jsonResponse({
              'rt_cd': '0',
              'output': {
                'rsym': exchange == 'NYS' ? 'DNYSAI' : 'D${exchange}OTHER',
                'last': '10.00',
              },
            });
          }),
        );
        final match = await service.fetchSnapshot(
          holding(assetType: '주식', symbol: 'AI', currencyCode: 'USD'),
        );
        expect(match.currentPriceValue, 10);
        expect(match.isFallback, isFalse);
        expect(exchanges, ['NAS', 'NYS']);
        final missing = await service.fetchSnapshot(
          holding(assetType: '주식', symbol: 'UNKNOWN', currencyCode: 'USD'),
        );
        expect(missing.isFallback, isTrue);
        expect(missing.exchangeNotFound, isTrue);
        expect(exchanges.skip(2), ['NAS', 'NYS', 'AMS']);
      },
    );

    test('parses ETF summary and top component quotes', () async {
      final service = MarketDataService.test(
        kisBaseUrl: 'https://kis.test',
        kisAppKey: 'app-key',
        kisAppSecret: 'app-secret',
        adapter: MockMarketAdapter((request) async {
          if (request.method == 'POST') {
            return jsonResponse({
              'access_token': 'token-1',
              'expires_in': 3600,
            });
          }

          if (request.url.path.endsWith('/inquire-price')) {
            expect(request.headers['tr_id'], 'FHPST02400000');
            return jsonResponse({
              'rt_cd': '0',
              'output': {
                'stck_prpr': '10250',
                'bstp_kor_isnm': 'ETF',
                'prdy_vrss': '50',
                'prdy_vrss_sign': '2',
                'prdy_ctrt': '0.49',
                'stck_prdy_clpr': '10200',
                'stck_oprc': '10100',
                'stck_hgpr': '10300',
                'stck_lwpr': '10000',
                'acml_vol': '100000',
                'stck_dryy_hgpr': '12000',
                'stck_dryy_lwpr': '9000',
                'nav': '10240',
                'nav_prdy_ctrt': '0.33',
                'nav_prdy_vrss_sign': '2',
                'trc_errt': '0.04',
                'dprt': '0.10',
                'etf_ntas_ttam': '123000000000',
                'frgn_hldn_qty_rate': '2.5',
                'etf_dvdn_cycl': '분기',
                'etf_div_name': '국내주식',
                'stck_lstn_date': '20200102',
                'crcd': 'KRW',
              },
            });
          }

          expect(
            request.url.path.endsWith('/inquire-component-stock-price'),
            isTrue,
          );
          expect(request.headers['tr_id'], 'FHKST121600C0');
          expect(request.url.queryParameters['FID_COND_SCR_DIV_CODE'], '11216');
          return jsonResponse({
            'rt_cd': '0',
            'output1': {
              'etf_cnfg_issu_cnt': '2',
              'etf_cnfg_issu_avls': '1000000000',
              'etf_ntas_ttam': '123000000000',
              'etf_cu_unit_scrt_cnt': '50000',
              'oprc_nav': '10100',
              'hprc_nav': '10300',
              'lprc_nav': '10000',
            },
            'output2': [
              {
                'stck_shrn_iscd': '005930',
                'hts_kor_isnm': '삼성전자',
                'stck_prpr': '70000',
                'prdy_ctrt': '1.2',
                'prdy_vrss_sign': '2',
                'etf_cnfg_issu_rlim': '25.5',
                'etf_vltn_amt': '255000000',
              },
              {
                'stck_shrn_iscd': '000660',
                'hts_kor_isnm': 'SK하이닉스',
                'stck_prpr': '150000',
                'prdy_ctrt': '0.8',
                'prdy_vrss_sign': '5',
                'etf_cnfg_issu_rlim': '18.0',
                'etf_vltn_amt': '180000000',
              },
            ],
          });
        }),
      );

      final snapshot = await service.fetchSnapshot(
        holding(assetType: '펀드', assetTitle: 'KODEX 테스트', symbol: '069500'),
        includeFundComponents: true,
      );

      expect(snapshot.currentPriceValue, 10250);
      expect(snapshot.nav, '₩10,240');
      expect(snapshot.navChangeRate, '+0.33%');
      expect(snapshot.trackingError, '0.04%');
      expect(snapshot.listingDate, '2020-01-02');
      expect(snapshot.etfComponentCount, '2');
      expect(snapshot.hasCompleteEtfFundInfo, isTrue);
      expect(snapshot.etfTopComponents, hasLength(2));
      expect(snapshot.etfTopComponents.first.code, '005930');
      expect(snapshot.etfTopComponents.first.changeRate, '+1.20%');
      expect(snapshot.etfTopComponents.last.changeRate, '-0.80%');
    });

    test(
      'can read ETF summary while the independent NAV request is pending',
      () async {
        final componentResponse = Completer<http.Response>();
        final componentRequested = Completer<void>();
        var tokenRequestCount = 0;
        final service = MarketDataService.test(
          kisBaseUrl: 'https://kis.test',
          kisAppKey: 'app-key',
          kisAppSecret: 'app-secret',
          adapter: MockMarketAdapter((request) async {
            if (request.method == 'POST') {
              tokenRequestCount += 1;
              return jsonResponse({
                'access_token': 'token-1',
                'expires_in': 3600,
              });
            }
            if (request.url.path.endsWith('/inquire-component-stock-price')) {
              componentRequested.complete();
              return componentResponse.future;
            }
            return jsonResponse({
              'rt_cd': '0',
              'output': {'stck_prpr': '10250', 'stck_prdy_clpr': '10200'},
            });
          }),
        );
        final fund = holding(assetType: '펀드', symbol: '069500');

        final summaryRequest = service.fetchSnapshot(fund);
        final detailsRequest = service.fetchFundMarketDetails(fund);
        await componentRequested.future;

        final summary = await summaryRequest;
        expect(summary.previousClose, '₩10,200');
        expect(summary.isFallback, isFalse);
        expect(componentResponse.isCompleted, isFalse);
        expect(tokenRequestCount, 1);

        componentResponse.complete(
          jsonResponse({
            'rt_cd': '0',
            'output1': {
              'oprc_nav': '10100',
              'hprc_nav': '10300',
              'lprc_nav': '10000',
            },
          }),
        );
        final details = await detailsRequest;
        expect(details?.navOpen, '₩10,100');
        expect(details?.navHigh, '₩10,300');
        expect(details?.navLow, '₩10,000');
      },
    );

    test('keeps ETF summary when component quote request fails', () async {
      var componentRequestCount = 0;
      final service = MarketDataService.test(
        kisBaseUrl: 'https://kis.test',
        kisAppKey: 'app-key',
        kisAppSecret: 'app-secret',
        adapter: MockMarketAdapter((request) async {
          if (request.method == 'POST') {
            return jsonResponse({
              'access_token': 'token-1',
              'expires_in': 3600,
            });
          }

          if (request.url.path.endsWith('/inquire-price')) {
            return jsonResponse({
              'rt_cd': '0',
              'output': {
                'stck_prpr': '10250',
                'nav': '10240',
                'etf_ntas_ttam': '123000000000',
              },
            });
          }

          componentRequestCount += 1;
          return jsonResponse({
            'rt_cd': '1',
            'msg_cd': 'MCA00000',
            'msg1': 'invalid screen division code',
          });
        }),
      );

      final snapshot = await service.fetchSnapshot(
        holding(assetType: '펀드', assetTitle: 'KODEX 테스트', symbol: '069500'),
        includeFundComponents: true,
      );

      expect(componentRequestCount, 1);
      expect(snapshot.currentPriceValue, 10250);
      expect(snapshot.currentPrice, '₩10,250');
      expect(snapshot.nav, '₩10,240');
      expect(snapshot.netAssets, '₩123,000,000,000');
      expect(snapshot.etfComponentCount, '-');
      expect(snapshot.etfNetAssetsTotal, '-');
      expect(snapshot.hasCompleteEtfFundInfo, isFalse);
      expect(snapshot.etfTopComponents, isEmpty);
    });

    test('falls back when ETF summary request fails', () async {
      var quoteRequestCount = 0;
      final service = MarketDataService.test(
        kisBaseUrl: 'https://kis.test',
        kisAppKey: 'app-key',
        kisAppSecret: 'app-secret',
        adapter: MockMarketAdapter((request) async {
          if (request.method == 'POST') {
            return jsonResponse({
              'access_token': 'token-1',
              'expires_in': 3600,
            });
          }

          quoteRequestCount += 1;
          return jsonResponse({
            'rt_cd': '1',
            'msg_cd': 'MCA00000',
            'msg1': 'ETF summary unavailable',
          });
        }),
      );

      final snapshot = await service.fetchSnapshot(
        holding(assetType: '펀드', assetTitle: 'KODEX 테스트', symbol: '069500'),
      );

      expect(quoteRequestCount, 1);
      expect(snapshot.isFallback, isTrue);
      expect(snapshot.currentPriceValue, 1000);
      expect(snapshot.currentPrice, '₩1,000');
      expect(snapshot.netAssets, '-');
      expect(snapshot.etfComponentCount, '-');
      expect(snapshot.hasCompleteEtfFundInfo, isFalse);
      expect(snapshot.etfTopComponents, isEmpty);
    });

    test(
      'clears stale token and retries once after HTTP auth failure',
      () async {
        var tokenRequests = 0;
        var quoteRequests = 0;
        final service = MarketDataService.test(
          kisBaseUrl: 'https://kis.test',
          kisAppKey: 'app-key',
          kisAppSecret: 'app-secret',
          adapter: MockMarketAdapter((request) async {
            if (request.method == 'POST') {
              tokenRequests += 1;
              return jsonResponse({
                'access_token': 'token-$tokenRequests',
                'expires_in': 3600,
              });
            }

            quoteRequests += 1;
            if (quoteRequests == 1) {
              expect(request.headers['authorization'], 'Bearer token-1');
              return http.Response('unauthorized', 401);
            }
            expect(request.headers['authorization'], 'Bearer token-2');
            return jsonResponse({
              'rt_cd': '0',
              'output': {'stck_prpr': '71000'},
            });
          }),
        );

        final snapshot = await service.fetchSnapshot(
          holding(assetType: '주식', assetTitle: '삼성전자', symbol: '005930'),
        );

        expect(tokenRequests, 2);
        expect(quoteRequests, 2);
        expect(snapshot.currentPrice, '₩71,000');
      },
    );

    test(
      'clears stale token and retries once after KIS business auth error',
      () async {
        var tokenRequests = 0;
        var quoteRequests = 0;
        final service = MarketDataService.test(
          kisBaseUrl: 'https://kis.test',
          kisAppKey: 'app-key',
          kisAppSecret: 'app-secret',
          adapter: MockMarketAdapter((request) async {
            if (request.method == 'POST') {
              tokenRequests += 1;
              return jsonResponse({
                'access_token': 'token-$tokenRequests',
                'expires_in': 3600,
              });
            }

            quoteRequests += 1;
            if (quoteRequests == 1) {
              return jsonResponse({
                'rt_cd': '1',
                'msg_cd': 'EGW00123',
                'msg1': 'token expired',
              });
            }
            expect(request.headers['authorization'], 'Bearer token-2');
            return jsonResponse({
              'rt_cd': '0',
              'output': {'stck_prpr': '72000'},
            });
          }),
        );

        final snapshot = await service.fetchSnapshot(
          holding(assetType: '주식', assetTitle: '삼성전자', symbol: '005930'),
        );

        expect(tokenRequests, 2);
        expect(quoteRequests, 2);
        expect(snapshot.currentPrice, '₩72,000');
      },
    );
  });
}
