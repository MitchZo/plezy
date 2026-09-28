import 'package:flutter/services.dart';

abstract interface class KeychainStore {
  Future<String?> read(String account);
  Future<void> write(String account, String value);
  Future<void> delete(String account);
}

final class MethodChannelKeychainStore implements KeychainStore {
  const MethodChannelKeychainStore();

  static const MethodChannel _channel = MethodChannel('com.plezy/keychain');

  @override
  Future<String?> read(String account) => _channel.invokeMethod<String>('read', {'account': account});

  @override
  Future<void> write(String account, String value) =>
      _channel.invokeMethod<void>('write', {'account': account, 'value': value});

  @override
  Future<void> delete(String account) => _channel.invokeMethod<void>('delete', {'account': account});
}

const KeychainStore? platformKeychain = bool.fromEnvironment('TVOS_BUILD') ? MethodChannelKeychainStore() : null;
