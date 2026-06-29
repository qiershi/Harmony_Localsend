import socket from '@ohos.net.socket';
import fs from '@ohos.file.fs';
import {
  API_INFO, API_PREPARE_UPLOAD, API_UPLOAD, API_CANCEL,
  DeviceInfo, PrepareUploadResponse, AnnounceMessage,
  TransferSession, generateToken
} from '../model/Models';

// ── Callback types ──
export type PrepareCallback = (session: TransferSession) => void;
export type FileReceivedCallback = (sessionId: string, fileId: string, savedPath: string) => void;
export type CancelCallback = (sessionId: string) => void;

interface ParsedRequest {
  method: string;
  path: string;
  headers: Map<string, string>;
  query: Record<string, string>;
}

interface ClientBuffer {
  data: ArrayBuffer;
  headerEnd: number;
  contentLength: number;
}

interface TcpMessageEvent {
  message: ArrayBuffer;
  remoteInfo: socket.SocketRemoteInfo;
}

export class HttpServerService {
  private server: socket.TCPSocketServer | null = null;
  private port: number = 53317;
  private running: boolean = false;
  private ownInfo: DeviceInfo;
  private saveDir: string;

  private onPrepare: PrepareCallback | null = null;
  private onFileReceived: FileReceivedCallback | null = null;
  private onCancel: CancelCallback | null = null;

  constructor(ownInfo: DeviceInfo, saveDir: string) {
    this.ownInfo = ownInfo;
    this.saveDir = saveDir;
  }

  setCallbacks(
    onPrepare: PrepareCallback | null,
    onFile: FileReceivedCallback | null,
    onCancel: CancelCallback | null
  ): void {
    this.onPrepare = onPrepare;
    this.onFileReceived = onFile;
    this.onCancel = onCancel;
  }

  async start(): Promise<void> {
    if (this.running) {
      return;
    }

    this.server = socket.constructTCPSocketServerInstance();

    await this.server.listen({
      address: '0.0.0.0',
      port: this.port,
      family: 1
    });

    this.server.on('connect', (client: socket.TCPSocketConnection) => {
      this.handleClient(client);
    });

    this.running = true;
    console.info('[HttpServer] listening on port', this.port);
  }

  async stop(): Promise<void> {
    if (!this.running) {
      return;
    }
    this.running = false;

    if (this.server) {
      try {
        this.server.off('connect');
        await this.server.close();
      } catch (_) {
        // ignore
      }
      this.server = null;
    }
    console.info('[HttpServer] stopped');
  }

  // ── client handling ──

  private handleClient(client: socket.TCPSocketConnection): void {
    let buf = new ArrayBuffer(0);
    let headerEnd = -1;
    let contentLength = 0;

    client.on('message', async (value: TcpMessageEvent) => {
      // Append incoming data to buffer
      buf = concatBuf(buf, value.message);

      // Try to find header terminator
      if (headerEnd === -1) {
        headerEnd = findHeaderEnd(buf);
        if (headerEnd === -1) {
          return; // headers not complete yet
        }
        contentLength = parseContentLength(buf, headerEnd);
      }

      const bodyStart = headerEnd + 4; // skip \r\n\r\n
      const totalNeeded = bodyStart + contentLength;

      if (buf.byteLength < totalNeeded) {
        return; // body not complete yet
      }

      // Full request received — parse and dispatch
      const headerText = buf2str(buf.slice(0, headerEnd));
      const bodyBuf = buf.slice(bodyStart, bodyStart + contentLength);
      const parsed = parseRequest(headerText);

      if (parsed) {
        await this.dispatch(client, parsed, bodyBuf);
        // Reset for potential keep-alive (but we close after each response)
        buf = new ArrayBuffer(0);
        headerEnd = -1;
        contentLength = 0;
      }
    });

    client.on('close', () => {
      // connection closed
    });

    client.on('error', (err: Error) => {
      console.error('[HttpServer] client error:', err.message);
    });
  }

  private async dispatch(
    client: socket.TCPSocketConnection,
    req: ParsedRequest,
    body: ArrayBuffer
  ): Promise<void> {
    const purePath = req.path.split('?')[0];

    try {
      if (req.method === 'GET' && purePath === API_INFO) {
        const infoResp: AnnounceMessage = {
          alias: this.ownInfo.alias,
          version: this.ownInfo.version,
          deviceModel: this.ownInfo.deviceModel,
          deviceType: this.ownInfo.deviceType,
          fingerprint: this.ownInfo.fingerprint,
          port: this.port,
          protocol: 'http',
          download: true,
          announce: false
        };
        this.replyJson(client, 200, infoResp as Object);
        return;
      }

      if (req.method === 'POST' && purePath === API_PREPARE_UPLOAD) {
        await this.handlePrepareUpload(client, body);
        return;
      }

      if (req.method === 'POST' && purePath === API_UPLOAD) {
        await this.handleUpload(client, req, body);
        return;
      }

      if (req.method === 'POST' && purePath === API_CANCEL) {
        await this.handleCancel(client, body);
        return;
      }

      this.reply(client, 404, 'Not Found');
    } catch (e) {
      console.error('[HttpServer] dispatch error:', JSON.stringify(e));
      this.reply(client, 500, 'Internal Server Error');
    }
  }

  // ── route handlers ──

  private handlePrepareUpload(client: socket.TCPSocketConnection, body: ArrayBuffer): void {
    const text = buf2str(body);
    const payload = JSON.parse(text) as Record<string, Object>;
    const info = payload['info'] as Record<string, Object> | undefined;
    const files = payload['files'] as Record<string, Object> | undefined;

    if (!info || !files) {
      this.reply(client, 400, 'Bad Request');
      return;
    }

    const sessionId = 'sess-' + Date.now() + '-' + Math.random().toString(36).substring(2, 6);
    const tokens: Record<string, string> = {};

    const session = new TransferSession();
    session.sessionId = sessionId;
    session.direction = 'receive';
    session.device.alias = (info['alias'] as string) || 'Unknown';
    session.device.fingerprint = (info['fingerprint'] as string) || '';
    session.device.ip = (info['ip'] as string) || '';
    session.device.port = (info['port'] as number) || 53317;

    const fileIds = Object.keys(files);
    for (const fid of fileIds) {
      const meta = files[fid] as Record<string, Object>;
      tokens[fid] = generateToken();
      session.tokens[fid] = tokens[fid];
      session.fileNames[fid] = (meta['fileName'] as string) || fid;
      session.fileSizes[fid] = (meta['size'] as number) || 0;
      session.totalBytes += (meta['size'] as number) || 0;
      session.progress[fid] = 0;
    }

    if (this.onPrepare) {
      this.onPrepare(session);
    }

    const resp: PrepareUploadResponse = {
      sessionId: sessionId,
      files: tokens
    };

    this.replyJson(client, 200, resp as Object);
  }

  private async handleUpload(
    client: socket.TCPSocketConnection,
    req: ParsedRequest,
    body: ArrayBuffer
  ): Promise<void> {
    const sessionId = req.query['sessionId'] || '';
    const fileId = req.query['fileId'] || '';
    const token = req.query['token'] || '';

    if (!sessionId || !fileId) {
      this.reply(client, 400, 'Missing sessionId or fileId');
      return;
    }

    // Save file to disk
    const fileName = fileId;
    const filePath = this.saveDir + '/' + fileName;

    try {
      const file = fs.openSync(filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, body);
      fs.closeSync(file);

      if (this.onFileReceived) {
        this.onFileReceived(sessionId, fileId, filePath);
      }

      this.reply(client, 200, 'OK');
    } catch (err) {
      console.error('[HttpServer] file write error:', JSON.stringify(err));
      this.reply(client, 500, 'Failed to save file');
    }
  }

  private handleCancel(client: socket.TCPSocketConnection, body: ArrayBuffer): void {
    try {
      const text = buf2str(body);
      const payload = JSON.parse(text) as Record<string, string>;
      const sessionId = payload['sessionId'] || '';

      if (this.onCancel) {
        this.onCancel(sessionId);
      }
      this.reply(client, 200, 'OK');
    } catch (_) {
      this.reply(client, 400, 'Bad Request');
    }
  }

  // ── response helpers ──

  private reply(client: socket.TCPSocketConnection, code: number, body: string): void {
    const status = STATUS_TEXTS[code] || 'Unknown';
    const resp = 'HTTP/1.1 ' + code + ' ' + status + '\r\n' +
      'Content-Length: ' + body.length + '\r\n' +
      'Content-Type: text/plain\r\n' +
      'Connection: close\r\n\r\n' +
      body;
    client.send({ data: resp }).catch(() => {});
    client.close().catch(() => {});
  }

  private replyJson(client: socket.TCPSocketConnection, code: number, data: Object): void {
    const body = JSON.stringify(data);
    const status = STATUS_TEXTS[code] || 'Unknown';
    const resp = 'HTTP/1.1 ' + code + ' ' + status + '\r\n' +
      'Content-Length: ' + body.length + '\r\n' +
      'Content-Type: application/json\r\n' +
      'Connection: close\r\n\r\n' +
      body;
    client.send({ data: resp }).catch(() => {});
    client.close().catch(() => {});
  }
}

// ── HTTP parsing helpers ──

function findHeaderEnd(buf: ArrayBuffer): number {
  const v = new Uint8Array(buf);
  for (let i = 0; i < v.length - 3; i++) {
    if (v[i] === 0x0D && v[i + 1] === 0x0A && v[i + 2] === 0x0D && v[i + 3] === 0x0A) {
      return i;
    }
  }
  return -1;
}

function parseContentLength(buf: ArrayBuffer, headerEnd: number): number {
  const headerText = buf2str(buf.slice(0, headerEnd));
  const lines = headerText.split('\r\n');
  for (const line of lines) {
    if (line.toLowerCase().startsWith('content-length:')) {
      return parseInt(line.substring(15).trim()) || 0;
    }
  }
  return 0;
}

function parseRequest(headerText: string): ParsedRequest | null {
  const lines = headerText.split('\r\n');
  if (lines.length === 0) {
    return null;
  }

  const first = lines[0].split(' ');
  if (first.length < 2) {
    return null;
  }

  const method = first[0].toUpperCase();
  const fullPath = first[1];

  const headers = new Map<string, string>();
  for (let i = 1; i < lines.length; i++) {
    const ci = lines[i].indexOf(':');
    if (ci > 0) {
      headers.set(lines[i].substring(0, ci).toLowerCase(), lines[i].substring(ci + 1).trim());
    }
  }

  // parse query string
  const query: Record<string, string> = {};
  const qi = fullPath.indexOf('?');
  const path = qi >= 0 ? fullPath.substring(0, qi) : fullPath;
  if (qi >= 0) {
    fullPath.substring(qi + 1).split('&').forEach((pair) => {
      const parts = pair.split('=');
      query[decode(parts[0])] = decode(parts[1] || '');
    });
  }

  return { method, path, headers, query };
}

function concatBuf(a: ArrayBuffer, b: ArrayBuffer): ArrayBuffer {
  const result = new Uint8Array(a.byteLength + b.byteLength);
  result.set(new Uint8Array(a), 0);
  result.set(new Uint8Array(b), a.byteLength);
  return result.buffer;
}

function buf2str(buf: ArrayBuffer): string {
  const arr = new Uint8Array(buf);
  let s = '';
  for (let i = 0; i < arr.length; i++) {
    s += String.fromCharCode(arr[i]);
  }
  return s;
}

function decode(s: string): string {
  try {
    return decodeURIComponent(s);
  } catch (_) {
    return s;
  }
}

const STATUS_TEXTS: Record<number, string> = {
  200: 'OK',
  400: 'Bad Request',
  404: 'Not Found',
  500: 'Internal Server Error'
};
