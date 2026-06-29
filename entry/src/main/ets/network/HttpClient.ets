import http from '@ohos.net.http';
import fs from '@ohos.file.fs';
import {
  API_PREPARE_UPLOAD, API_UPLOAD, API_CANCEL,
  PrepareUploadRequest, PrepareUploadResponse,
  AnnounceMessage, FileInfo, FileMeta, PROTOCOL_VERSION
} from '../model/Models';

/*
 * HTTP client for communicating with remote LocalSend devices.
 * Handles: prepare-upload, file upload, cancel.
 */
export class HttpClient {
  private baseUrl: string;

  constructor(host: string, port: number) {
    this.baseUrl = 'http://' + host + ':' + port;
  }

  /*
   * Send prepare-upload request with file metadata.
   * Returns the sessionId and access tokens.
   */
  async prepareUpload(
    ownInfo: AnnounceMessage,
    files: FileInfo[]
  ): Promise<PrepareUploadResponse> {
    const fileMap: Record<string, FileMeta> = {};
    for (const f of files) {
      const meta: FileMeta = {
        id: f.id,
        fileName: f.fileName,
        size: f.size,
        fileType: f.fileType,
        sha256: '',
        preview: ''
      };
      fileMap[f.id] = meta;
    }

    const body: PrepareUploadRequest = {
      info: {
        alias: ownInfo.alias,
        version: PROTOCOL_VERSION,
        deviceModel: ownInfo.deviceModel,
        deviceType: ownInfo.deviceType,
        fingerprint: ownInfo.fingerprint,
        port: ownInfo.port,
        protocol: 'http',
        download: true,
        announce: true
      },
      files: fileMap
    };

    const resp = await this.post(API_PREPARE_UPLOAD, JSON.stringify(body));
    return JSON.parse(resp) as PrepareUploadResponse;
  }

  /*
   * Upload a single file as binary body.
   */
  async uploadFile(
    sessionId: string,
    fileId: string,
    token: string,
    fileUri: string
  ): Promise<boolean> {
    const query = '?sessionId=' + encodeURIComponent(sessionId) +
      '&fileId=' + encodeURIComponent(fileId) +
      '&token=' + encodeURIComponent(token);

    const url = this.baseUrl + API_UPLOAD + query;

    try {
      // read file data
      const file = fs.openSync(fileUri, fs.OpenMode.READ_ONLY);
      const stat = fs.statSync(fileUri);
      const bufSize = stat.size;
      const buf = new ArrayBuffer(bufSize);
      fs.readSync(file.fd, buf);
      fs.closeSync(file);

      // send HTTP request with binary body
      const httpReq = http.createHttp();
      const resp = await httpReq.request(url, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/octet-stream'
        },
        extraData: buf
      });

      httpReq.destroy();
      return resp.responseCode === 200;
    } catch (err) {
      console.error('[HttpClient] uploadFile error:', JSON.stringify(err));
      return false;
    }
  }

  /*
   * Cancel an in-progress transfer session.
   */
  async cancelTransfer(sessionId: string): Promise<void> {
    const body = JSON.stringify({ sessionId: sessionId });
    await this.post(API_CANCEL, body);
  }

  // ── private ──

  private async post(path: string, body: string): Promise<string> {
    const url = this.baseUrl + path;
    const httpReq = http.createHttp();
    try {
      const resp = await httpReq.request(url, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/json'
        },
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 30000
      });
      httpReq.destroy();
      return resp.result as string;
    } catch (err) {
      httpReq.destroy();
      throw new Error('HTTP request failed: ' + JSON.stringify(err));
    }
  }
}
