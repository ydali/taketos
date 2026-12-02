import 'enum.dart';

mixin RequestInfo {
  String requestId = '';
  String id2 = '';
  int statusCode = 0;
  Map<String, String> header = {};
}

class Owner {
  String id;

  Owner([this.id = '']);
}

class Grant {
  Grantee grantee = Grantee();

  PermissionType? permission;

  Grant([Grantee? grantee, this.permission]) {
    if (grantee != null) {
      this.grantee = grantee;
    }
  }
}

class Grantee {
  String id;
  GranteeType? type;
  CannedType? canned;

  Grantee([this.id = '', this.type, this.canned]);
}

class ListedCommonPrefix {
  String prefix = '';
}
