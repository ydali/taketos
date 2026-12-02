enum AclType {
  aclPrivate,
  aclPublicRead,
  aclPublicReadWrite,
  aclAuthenticatedRead,
  aclBucketOwnerRead,
  aclBucketOwnerFullControl,
  aclBucketOwnerEntrusted,
  aclDefault
}

String transAclType(AclType acl) {
  switch (acl) {
    case AclType.aclPrivate:
      return 'private';
    case AclType.aclPublicRead:
      return 'public-read';
    case AclType.aclPublicReadWrite:
      return 'public-read-write';
    case AclType.aclAuthenticatedRead:
      return 'authenticated-read';
    case AclType.aclBucketOwnerRead:
      return 'bucket-owner-read';
    case AclType.aclBucketOwnerFullControl:
      return 'bucket-owner-full-control';
    case AclType.aclBucketOwnerEntrusted:
      return 'bucket-owner-entrusted';
    case AclType.aclDefault:
      return 'default';
  }
}

AclType? parseAclType(String acl) {
  switch (acl) {
    case 'private':
      return AclType.aclPrivate;
    case 'public-read':
      return AclType.aclPublicRead;
    case 'public-read-write':
      return AclType.aclPublicReadWrite;
    case 'authenticated-read':
      return AclType.aclAuthenticatedRead;
    case 'bucket-owner-read':
      return AclType.aclBucketOwnerRead;
    case 'bucket-owner-full-control':
      return AclType.aclBucketOwnerFullControl;
    case 'bucket-owner-entrusted':
      return AclType.aclBucketOwnerEntrusted;
    case 'default':
      return AclType.aclDefault;
  }
  return null;
}

enum HttpMethod {
  httpMethodGet,
  httpMethodHead,
  httpMethodPut,
  httpMethodPost,
  httpMethodDelete,
}

String transHttpMethod(HttpMethod method) {
  switch (method) {
    case HttpMethod.httpMethodGet:
      return 'GET';
    case HttpMethod.httpMethodHead:
      return 'HEAD';
    case HttpMethod.httpMethodPut:
      return 'PUT';
    case HttpMethod.httpMethodPost:
      return 'POST';
    case HttpMethod.httpMethodDelete:
      return 'DELETE';
  }
}

enum StorageClassType {
  storageClassStandard,
  storageClassIa,
  storageClassArchiveFr,
  storageClassIntelligentTiering,
  storageClassColdArchive,
  storageClassArchive,
  storageClassDeepColdArchive,
}

String transStorageClassType(StorageClassType sc) {
  switch (sc) {
    case StorageClassType.storageClassStandard:
      return 'STANDARD';
    case StorageClassType.storageClassIa:
      return 'IA';
    case StorageClassType.storageClassArchiveFr:
      return 'ARCHIVE_FR';
    case StorageClassType.storageClassIntelligentTiering:
      return 'INTELLIGENT_TIERING';
    case StorageClassType.storageClassColdArchive:
      return 'COLD_ARCHIVE';
    case StorageClassType.storageClassArchive:
      return 'ARCHIVE';
    case StorageClassType.storageClassDeepColdArchive:
      return 'DEEP_COLD_ARCHIVE';
  }
}

StorageClassType? parseStorageClassType(String sc) {
  switch (sc) {
    case 'STANDARD':
      return StorageClassType.storageClassStandard;
    case 'IA':
      return StorageClassType.storageClassIa;
    case 'ARCHIVE_FR':
      return StorageClassType.storageClassArchiveFr;
    case 'INTELLIGENT_TIERING':
      return StorageClassType.storageClassIntelligentTiering;
    case 'COLD_ARCHIVE':
      return StorageClassType.storageClassColdArchive;
    case 'ARCHIVE':
      return StorageClassType.storageClassArchive;
    case 'DEEP_COLD_ARCHIVE':
      return StorageClassType.storageClassDeepColdArchive;
  }

  return null;
}

enum AzRedundancyType {
  azRedundancySingleAz,
  azRedundancyMultiAz,
}

String transAzRedundancyType(AzRedundancyType az) {
  switch (az) {
    case AzRedundancyType.azRedundancySingleAz:
      return 'single-az';
    case AzRedundancyType.azRedundancyMultiAz:
      return 'multi-az';
  }
}

AzRedundancyType? parseAzRedundancyType(String az) {
  switch (az) {
    case 'single-az':
      return AzRedundancyType.azRedundancySingleAz;
    case 'multi-az':
      return AzRedundancyType.azRedundancyMultiAz;
  }
  return null;
}

enum MetadataDirectiveType {
  metadataDirectiveCopy,
  metadataDirectiveReplace,
}

String transMetadataDirectiveType(MetadataDirectiveType mdt) {
  switch (mdt) {
    case MetadataDirectiveType.metadataDirectiveCopy:
      return 'COPY';
    case MetadataDirectiveType.metadataDirectiveReplace:
      return 'REPLACE';
  }
}

enum TaggingDirectiveType {
  taggingDirectiveCopy,
  taggingDirectiveReplace,
}

String transTaggingDirectiveType(TaggingDirectiveType td) {
  switch (td) {
    case TaggingDirectiveType.taggingDirectiveCopy:
      return 'Copy';
    case TaggingDirectiveType.taggingDirectiveReplace:
      return 'Replace';
  }
}

enum PermissionType {
  permissionRead,
  permissionWrite,
  permissionReadAcp,
  permissionWriteAcp,
  permissionFullControl,
}

PermissionType? parsePermissionType(String p) {
  switch (p) {
    case 'READ':
      return PermissionType.permissionRead;
    case 'WRITE':
      return PermissionType.permissionWrite;
    case 'READ_ACP':
      return PermissionType.permissionReadAcp;
    case 'WRITE_ACP':
      return PermissionType.permissionWriteAcp;
    case 'FULL_CONTROL':
      return PermissionType.permissionFullControl;
  }
  return null;
}

String transPermissionType(PermissionType pt) {
  switch (pt) {
    case PermissionType.permissionRead:
      return 'READ';
    case PermissionType.permissionWrite:
      return 'WRITE';
    case PermissionType.permissionReadAcp:
      return 'READ_ACP';
    case PermissionType.permissionWriteAcp:
      return 'WRITE_ACP';
    case PermissionType.permissionFullControl:
      return 'FULL_CONTROL';
  }
}

enum GranteeType {
  granteeGroup,
  granteeUser,
}

GranteeType? parseGranteeType(String gt) {
  switch (gt) {
    case 'Group':
      return GranteeType.granteeGroup;
    case 'CanonicalUser':
      return GranteeType.granteeUser;
  }
  return null;
}

String transGranteeType(GranteeType gt) {
  switch (gt) {
    case GranteeType.granteeGroup:
      return 'Group';
    case GranteeType.granteeUser:
      return 'CanonicalUser';
  }
}

enum CannedType {
  cannedAllUsers,
  cannedAuthenticatedUsers,
}

CannedType? parseCannedType(String ct) {
  switch (ct) {
    case 'AllUsers':
      return CannedType.cannedAllUsers;
    case 'AuthenticatedUsers':
      return CannedType.cannedAuthenticatedUsers;
  }
  return null;
}

String transCannedType(CannedType ct) {
  switch (ct) {
    case CannedType.cannedAllUsers:
      return 'AllUsers';
    case CannedType.cannedAuthenticatedUsers:
      return 'AuthenticatedUsers';
  }
}

enum ReplicationStatusType {
  replicationStatusPending,
  replicationStatusComplete,
  replicationStatusFailed,
  replicationStatusReplica,
}

ReplicationStatusType? parseReplicationStatusType(String rsp) {
  switch (rsp) {
    case 'PENDING':
      return ReplicationStatusType.replicationStatusPending;
    case 'COMPLETE':
      return ReplicationStatusType.replicationStatusComplete;
    case 'FAILED':
      return ReplicationStatusType.replicationStatusFailed;
    case 'REPLICA':
      return ReplicationStatusType.replicationStatusReplica;
  }
  return null;
}

enum TierType {
  tierStandard,
  tierExpedited,
  tierBulk,
}

TierType? parseTierType(String tt) {
  switch (tt) {
    case 'Standard':
      return TierType.tierStandard;
    case 'Expedited':
      return TierType.tierExpedited;
    case 'Bulk':
      return TierType.tierBulk;
  }
  return null;
}

enum DocPreviewSrcType {
  docPreviewSrcTypeDoc,
  docPreviewSrcTypeDocx,
  docPreviewSrcTypePpt,
  docPreviewSrcTypePptx,
  docPreviewSrcTypeXls,
  docPreviewSrcTypeXlsx,
}

String transDocPreviewSrcType(DocPreviewSrcType st) {
  switch (st) {
    case DocPreviewSrcType.docPreviewSrcTypeDoc:
      return 'doc';
    case DocPreviewSrcType.docPreviewSrcTypeDocx:
      return 'docx';
    case DocPreviewSrcType.docPreviewSrcTypePpt:
      return 'ppt';
    case DocPreviewSrcType.docPreviewSrcTypePptx:
      return 'pptx';
    case DocPreviewSrcType.docPreviewSrcTypeXls:
      return 'xls';
    case DocPreviewSrcType.docPreviewSrcTypeXlsx:
      return 'xlsx';
  }
}

enum DocPreviewDstType {
  docPreviewDstTypePdf,
  docPreviewDstTypeHtml,
  docPreviewDstTypePng,
  docPreviewDstTypeJpg,
}

String transDocPreviewDstType(DocPreviewDstType dt) {
  switch (dt) {
    case DocPreviewDstType.docPreviewDstTypePdf:
      return 'pdf';
    case DocPreviewDstType.docPreviewDstTypeHtml:
      return 'html';
    case DocPreviewDstType.docPreviewDstTypePng:
      return 'png';
    case DocPreviewDstType.docPreviewDstTypeJpg:
      return 'jpg';
  }
}