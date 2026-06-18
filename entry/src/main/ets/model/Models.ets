/*
 * LocalSend v2 Protocol Models & Constants
 */

// ── Protocol Constants ──
export const MULTICAST_ADDR: string = '224.0.0.167';
export const MULTICAST_PORT: number = 53317;
export const HTTP_PORT: number = 53317;
export const PROTOCOL_VERSION: string = '2.0';

export const API_PREFIX: string = '/api/localsend/v2';
export const API_INFO: string = API_PREFIX + '/info';
export const API_PREPARE_UPLOAD: string = API_PREFIX + '/prepare-upload';
export const API_UPLOAD: string = API_PREFIX + '/upload';
export const API_CANCEL: string = API_PREFIX + '/cancel';

// ── Announcement Message ──
export interface AnnounceMessage {
  alias: string;
  version: string;
  deviceModel: string;
  deviceType: string;
  fingerprint: string;
  port: number;
  protocol: string;
  download: boolean;
  announce: boolean;
}

// ── Device Model ──
export class DeviceInfo {
  alias: string = '';
  fingerprint: string = '';
  ip: string = '';
  port: number = HTTP_PORT;
  deviceModel: string = '';
  deviceType: string = 'mobile';
  version: string = PROTOCOL_VERSION;
  download: boolean = true;
  lastSeen: number = Date.now();
}

// ── File Related ──
export class FileInfo {
  id: string = '';
  fileName: string = '';
  size: number = 0;
  fileType: string = '';
  uri: string = '';

  constructor(id: string, fileName: string, size: number, fileType: string, uri: string) {
    this.id = id;
    this.fileName = fileName;
    this.size = size;
    this.fileType = fileType;
    this.uri = uri;
  }
}

export interface FileMeta {
  id: string;
  fileName: string;
  size: number;
  fileType: string;
  sha256?: string;
  preview?: string;
}

// ── API Request/Response ──
export interface PrepareUploadRequest {
  info: AnnounceMessage;
  files: Record<string, FileMeta>;
}

export interface PrepareUploadResponse {
  sessionId: string;
  files: Record<string, string>; // fileId -> token
}

// ── Transfer Session ──
export class TransferSession {
  sessionId: string = '';
  device: DeviceInfo = new DeviceInfo();
  files: FileInfo[] = [];
  direction: 'send' | 'receive' = 'send';
  tokens: Record<string, string> = {};
  fileNames: Record<string, string> = {};
  fileSizes: Record<string, number> = {};
  status: 'pending' | 'transferring' | 'completed' | 'failed' = 'pending';
  progress: Record<string, number> = {};  // fileId -> percentage
  totalBytes: number = 0;
  transferredBytes: number = 0;
}

// ── Utility ──
export function generateUuid(): string {
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
    const r = Math.random() * 16 | 0;
    const v = c === 'x' ? r : (r & 0x3 | 0x8);
    return v.toString(16);
  });
}

export function generateToken(): string {
  return Math.random().toString(36).substring(2, 15) +
    Math.random().toString(36).substring(2, 15);
}

export function formatFileSize(bytes: number): string {
  if (bytes < 1024) {
    return bytes + ' B';
  }
  if (bytes < 1024 * 1024) {
    return (bytes / 1024).toFixed(1) + ' KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
  }
  return (bytes / (1024 * 1024 * 1024)).toFixed(1) + ' GB';
}
