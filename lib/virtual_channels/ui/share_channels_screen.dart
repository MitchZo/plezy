/// Share channels: a QR code for a phone on the same network, which opens a
/// page to save this TV's channels as a file or send a channel file here.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../channel_share.dart';
import '../channel_share_service.dart';
import '../share_server.dart';
import '../virtual_channels_provider.dart';
import 'import_channels_screen.dart';
import 'ztv_style.dart';

class ShareChannelsScreen extends StatefulWidget {
  const ShareChannelsScreen({super.key});

  @override
  State<ShareChannelsScreen> createState() => _ShareChannelsScreenState();
}

class _ShareChannelsScreenState extends State<ShareChannelsScreen> {
  late final ChannelShareServer _server;
  Uri? _address;
  bool _starting = true;
  String? _status;

  /// A file sent from the phone, waiting for the import screen.
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    final provider = context.read<VirtualChannelsProvider>();
    final vc = t.virtualChannels;
    _server = ChannelShareServer(
      export: () async {
        final file = await exportChannelFile(provider);
        unawaited(provider.noteBackup());
        if (mounted) setState(() => _status = vc.shareDownloaded(n: provider.channels.length));
        return file;
      },
      onReceived: (text) async {
        final file = ChannelFile.parse(text);
        if (file.channels.isEmpty) throw const ChannelFileException('no channels in it');
        if (!mounted || _importing) throw const ChannelFileException('busy with another file');
        unawaited(_openImport(file));
        return vc.shareSentToTv(n: file.channels.length);
      },
    );
    unawaited(_start());
  }

  Future<void> _start() async {
    Uri? address;
    try {
      address = await _server.start();
    } catch (e) {
      address = null;
    }
    if (mounted) {
      setState(() {
        _address = address;
        _starting = false;
      });
    }
  }

  Future<void> _openImport(ChannelFile file) async {
    setState(() {
      _importing = true;
      _status = t.virtualChannels.shareReceived(n: file.channels.length);
    });
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ImportChannelsScreen(file: file)));
    if (mounted) setState(() => _importing = false);
  }

  @override
  void dispose() {
    unawaited(_server.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final address = _address;
    return Scaffold(
      backgroundColor: Ztv.navy,
      body: Focus(
        autofocus: true,
        onKeyEvent: (_, event) => handleBackKeyNavigation(context, event),
        child: DecoratedBox(
          decoration: Ztv.background,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(56, 40, 56, 40),
              child: Row(
                crossAxisAlignment: .center,
                children: [
                  Container(
                    width: 300,
                    height: 300,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border.all(color: Ztv.sky, width: 4),
                    ),
                    child: address != null
                        ? QrImageView(data: address.toString(), version: QrVersions.auto, padding: EdgeInsets.zero)
                        : Center(
                            child: _starting
                                ? const CircularProgressIndicator()
                                : const Icon(Icons.wifi_off_rounded, size: 64, color: Ztv.navy),
                          ),
                  ),
                  const SizedBox(width: 48),
                  Expanded(
                    child: Column(
                      mainAxisSize: .min,
                      crossAxisAlignment: .start,
                      children: [
                        Text(
                          vc.shareChannels.toUpperCase(),
                          style: Ztv.text(30, weight: FontWeight.w800, color: Ztv.yellow, shadows: Ztv.dropShadow),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          address == null && !_starting ? vc.shareNoNetwork : vc.shareScan,
                          style: Ztv.text(20, weight: FontWeight.w500, color: Ztv.mist),
                        ),
                        const SizedBox(height: 14),
                        Text(vc.shareSave, style: Ztv.text(18, weight: FontWeight.w500, color: Ztv.white)),
                        const SizedBox(height: 6),
                        Text(vc.shareAdd, style: Ztv.text(18, weight: FontWeight.w500, color: Ztv.white)),
                        if (address != null) ...[
                          const SizedBox(height: 18),
                          Text(
                            vc.shareOrVisit(address: address.toString()),
                            style: Ztv.text(16, weight: FontWeight.w500, color: Ztv.sky),
                          ),
                        ],
                        const SizedBox(height: 18),
                        Text(
                          _status ?? vc.shareKeepOpen,
                          style: Ztv.text(18, weight: FontWeight.w700, color: _status == null ? Ztv.sky : Ztv.yellow),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
