const sdkVersion = 'v2.0.0';
const defaultMaxRetryCount = 3;
const defaultRequestTimeout = 120000;
const defaultConnectionTimeout = 10000;
const defaultSocketTimeout = 60000;
const defaultMaxConnections = 1024;
const defaultIdleTimeout = 60000;
const defaultEnableVerifySsl = true;
const defaultAutoRecognizeContentType = true;
const defaultIsCustomDomain = false;
const baseDelayMs = 100;
const maxDelayMs = 10000;
const defaultMaxKeys = 1000;

const regionMap = {
  'cn-beijing': 'https://tos-cn-beijing.volces.com',
  'cn-shanghai': 'https://tos-cn-shanghai.volces.com',
  'cn-guangzhou': 'https://tos-cn-guangzhou.volces.com',
  'ap-southeast-1': 'https://tos-ap-southeast-1.volces.com',
};

const schemaHttp = 'http://';
const schemaHttps = 'https://';

const headerContentType = 'Content-Type';
const headerContentTypeLower = 'content-type';
const headerContentMd5 = 'Content-MD5';
const headerContentLength = 'Content-Length';
const headerContentLengthLower = 'content-length';
const headerCacheControl = 'Cache-Control';
const headerContentLanguage = 'Content-Language';
const headerContentEncoding = 'Content-Encoding';
const headerContentDisposition = 'Content-Disposition';
const headerETag = 'ETag';
const headerLastModified = 'Last-Modified';
const headerExpires = 'Expires';
const headerHost = 'Host';
const headerSecurityToken = 'x-tos-security-token';
const headerContentSha256 = 'x-tos-content-sha256';
const headerRequestDate = 'x-tos-date';
const headerHostLower = 'host';
const headerLocation = 'Location';
const headerRange = 'Range';
const headerContentRange = 'Content-Range';
const headerIfMatch = 'If-Match';
const headerIfModifiedSince = 'If-Modified-Since';
const headerIfNoneMatch = 'If-None-Match';
const headerIfUnmodifiedSince = 'If-Unmodified-Since';
const headerPrefix = 'x-tos-';
const headerPrefixMeta = 'x-tos-meta-';
const headerAuthorization = 'Authorization';
const headerSdkRetryCount = 'x-sdk-retry-count';
const headerRetryAfter = 'Retry-After';
const headerRetryAfterLower = 'retry-after';
const headerRequestId = 'x-tos-request-id';
const headerId2 = 'x-tos-id-2';
const headerEc = 'x-tos-ec';
const headerAcl = 'x-tos-acl';
const headerGrantFullControl = 'x-tos-grant-full-control';
const headerGrantRead = 'x-tos-grant-read';
const headerGrantReadAcp = 'x-tos-grant-read-acp';
const headerGrantWrite = 'x-tos-grant-write';
const headerGrantWriteAcp = 'x-tos-grant-write-acp';
const headerStorageClass = 'x-tos-storage-class';
const headerAzRedundancy = 'x-tos-az-redundancy';
const headerProjectName = 'x-tos-project-name';
const headerBucketRegion = 'x-tos-bucket-region';
const headerWebsiteRedirectLocation = 'x-tos-website-redirect-location';
const headerObjectType = 'x-tos-object-type';
const headerHashCrc64ecma = 'x-tos-hash-crc64ecma';
const headerCopySource = 'x-tos-copy-source';
const headerCopySourceRange = 'x-tos-copy-source-range';
const headerCopySourceIfMatch = 'x-tos-copy-source-if-match';
const headerCopySourceIfModifiedSince = 'x-tos-copy-source-if-modified-since';
const headerCopySourceIfNoneMatch = 'x-tos-copy-source-if-none-match';
const headerCopySourceIfUnModifiedSince =
    'x-tos-copy-source-if-unmodified-since';
const headerSsecAlgorithm = 'x-tos-server-side-encryption-customer-algorithm';
const headerSsecKey = 'x-tos-server-side-encryption-customer-key';
const headerSsecKeyMd5 = 'x-tos-server-side-encryption-customer-key-md5';
const headerServerSideEncryption = 'x-tos-server-side-encryption';
const headerServerSideEncryptionKmsKeyId =
    'x-tos-server-side-encryption-kms-key-id';
const headerCopySourceSsecAlgorithm =
    'x-tos-copy-source-server-side-encryption-customer-algorithm';
const headerCopySourceSsecKey =
    'x-tos-copy-source-server-side-encryption-customer-key';
const headerCopySourceSsecKeyMd5 =
    'x-tos-copy-source-server-side-encryption-customer-key-md5';
const headerMetadataDirective = 'x-tos-metadata-directive';
const headerTrafficLimit = 'x-tos-traffic-limit';
const headerForbidOverwrite = 'x-tos-forbid-overwrite';
const headerObjectExpires = 'x-tos-object-expires';
const headerTagging = 'x-tos-tagging';
const headerTaggingDirective = 'x-tos-tagging-directive';
const headerXIfMatch = 'x-tos-if-match';
const headerCopySourceVersionId = 'x-tos-copy-source-version-id';
const headerVersionId = 'x-tos-version-id';
const headerDeleteMarker = 'x-tos-delete-marker';
const headerReplicationStatus = 'x-tos-replication-status';
const headerRestore = 'x-tos-restore';
const headerRestoreRequestDate = 'x-tos-restore-request-date';
const headerRestoreExpiryDays = 'x-tos-restore-expiry-days';
const headerRestoreTier = 'x-tos-restore-tier';
const headerNextAppendOffset = 'x-tos-next-append-offset';
const headerCallback = 'x-tos-callback';
const headerCallbackVar = 'x-tos-callback-var';
const headerCompleteAll = 'x-tos-complete-all';

const queryVersionId = 'versionId';
const queryPrefix = 'prefix';
const queryDelimiter = 'delimiter';
const queryEncodingType = 'encoding-type';
const queryMarker = 'marker';
const queryKeyMarker = 'key-marker';
const queryVersionIdMarker = 'version-id-marker';
const queryUploadIdMarker = 'upload-id-marker';
const queryMaxKeys = 'max-keys';
const queryMaxUploads = 'max-uploads';
const queryMaxParts = 'max-parts';
const queryPartNumberMarker = 'part-number-marker';
const queryFetchMeta = 'fetch-meta';
const queryFetchOwner = 'fetch-owner';
const queryStartAfter = 'start-after';
const queryContinuationToken = 'continuation-token';
const queryResponseCacheControl = 'response-cache-control';
const queryResponseContentDisposition = 'response-content-disposition';
const queryResponseContentEncoding = 'response-content-encoding';
const queryResponseContentLanguage = 'response-content-language';
const queryResponseContentType = 'response-content-type';
const queryResponseExpires = 'response-expires';
const queryOffset = 'offset';
const queryUploadId = 'uploadId';
const queryPartNumber = 'partNumber';
const queryProcess = 'x-tos-process';
const querySaveBucket = 'x-tos-save-bucket';
const querySaveObject = 'x-tos-save-object';
const queryDocDstType = 'x-tos-doc-dst-type';
const queryDocSrcType = 'x-tos-doc-src-type';
const queryDocPage = 'x-tos-doc-page';

const algorithm = 'TOS4-HMAC-SHA256';
const serviceTag = 'tos';
const requestTag = 'request';
const unsignedPayload = 'UNSIGNED_PAYLOAD';
const emptyHashPayload =
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
