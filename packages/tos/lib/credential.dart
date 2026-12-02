part of 'tos.dart';

abstract class _CredentialsProvider {
  _Credentials credentials(int expires);
}

abstract class _Credentials {
  String ak();

  String sk();

  String securityToken();
}

class _StaticCredentialsProvider extends _CredentialsProvider {
  final _CommonCredentials _credentials;

  _StaticCredentialsProvider(this._credentials);

  @override
  _Credentials credentials(int _) {
    return _credentials;
  }
}

class _CommonCredentials extends _Credentials {
  final String _ak;
  final String _sk;
  final String _securityToken;

  _CommonCredentials(this._ak, this._sk, [this._securityToken = '']);

  @override
  String ak() {
    return _ak;
  }

  @override
  String securityToken() {
    return _securityToken;
  }

  @override
  String sk() {
    return _sk;
  }
}
