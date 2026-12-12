import 'package:flutter/material.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/screens/asset_detail_page.dart';

class ClosedAssetsPage extends StatefulWidget {
  const ClosedAssetsPage({super.key});

  @override
  State<ClosedAssetsPage> createState() => _ClosedAssetsPageState();
}

class _ClosedAssetsPageState extends State<ClosedAssetsPage> {
  late Future<List<AssetItem>> _assets = _loadAssets();

  Future<List<AssetItem>> _loadAssets() async {
    final assets = await AppDatabase.instance.fetchAssets(includeClosed: true);
    return assets
        .where((asset) => asset.isClosed || asset.pendingClosed != null)
        .toList();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('사용 종료한 자산군')),
    body: FutureBuilder<List<AssetItem>>(
      future: _assets,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: () => setState(() => _assets = _loadAssets()),
              child: const Text('다시 불러오기'),
            ),
          );
        }
        final assets = snapshot.data ?? const [];
        if (assets.isEmpty) {
          return const Center(child: Text('사용 종료한 자산군이 없어요.'));
        }
        return ListView.builder(
          itemCount: assets.length,
          itemBuilder: (context, index) {
            final asset = assets[index];
            return ListTile(
              leading: Icon(asset.icon),
              title: Text(asset.displayName),
              subtitle: asset.pendingClosed == null
                  ? null
                  : const Text('동기화 대기'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => AssetDetailPage(
                      assetId: asset.id!,
                      assetClientId: asset.clientId,
                    ),
                  ),
                );
                if (mounted) setState(() => _assets = _loadAssets());
              },
            );
          },
        );
      },
    ),
  );
}
