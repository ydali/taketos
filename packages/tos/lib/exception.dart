import 'common.dart';

class TosException {
  String message = '';
  String requestUrl = '';
}

class TosClientException extends TosException {
  dynamic cause;

  TosClientException(this.cause);

  TosClientException.withMessage(String message, [this.cause]) {
    super.message = message;
  }

  @override
  String toString() {
    if (cause == null) {
      return 'message: $message';
    }
    return 'message: $message, cause: $cause';
  }
}

class TosServerException extends TosException with RequestInfo {
  String code = '';
  String hostId = '';
  String resource = '';
  String ec = '';
  String key = '';

  TosServerException(this.code, [this.ec = '']);

  TosServerException.withKey(this.key, [this.code = '', this.ec = '']);

  @override
  String toString() {
    if (ec == '') {
      return 'status_code: $statusCode, code: $code, request_id: $requestId, message: $message';
    }
    return 'status_code: $statusCode, code: $code, request_id: $requestId, ec: $ec, message: $message';
  }
}
