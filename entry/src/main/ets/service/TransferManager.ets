import { HttpClient } from '../network/HttpClient';
import {
  DeviceInfo, FileInfo, TransferSession,
  PrepareUploadResponse, AnnounceMessage, PROTOCOL_VERSION, HTTP_PORT
} from '../model/Models';
import { PrepareCallback, FileReceivedCallback, CancelCallback } from './HttpServerService';

/*
 * Coordinates send & receive transfers.
 * Holds active sessions and notifies UI of state changes.
 */
export type SessionChangeCallback = (session: TransferSession) => void;
export type ProgressCallback = (session: TransferSession) => void;

export class TransferManager {
  private sessions: Map<string, TransferSession> = new Map();
  private onSessionChange: SessionChangeCallback | null = null;
  private onProgress: ProgressCallback | null = null;

  onSessionChanged(cb: SessionChangeCallback): void {
    this.onSessionChange = cb;
  }

  onProgressChanged(cb: ProgressCallback): void {
    this.onProgress = cb;
  }

  getSessions(): TransferSession[] {
    return Array.from(this.sessions.values());
  }

  getSession(id: string): TransferSession | undefined {
    return this.sessions.get(id);
  }

  /*
   * Send files to a remote device.
   */
  async sendFiles(ownInfo: DeviceInfo, target: DeviceInfo, files: FileInfo[]): Promise<void> {
    const session = new TransferSession();
    session.sessionId = 'send-' + Date.now();
    session.device = target;
    session.files = files;
    session.direction = 'send';
    session.status = 'pending';

    for (const f of files) {
      session.progress[f.id] = 0;
    }

    this.sessions.set(session.sessionId, session);
    this.notifyChange(session);

    const client = new HttpClient(target.ip, target.port);

    // Step 1 – prepare-upload
    const ownAnnounce: AnnounceMessage = {
      alias: ownInfo.alias,
      version: PROTOCOL_VERSION,
      deviceModel: ownInfo.deviceModel,
      deviceType: ownInfo.deviceType,
      fingerprint: ownInfo.fingerprint,
      port: HTTP_PORT,
      protocol: 'http',
      download: true,
      announce: false
    };

    let resp: PrepareUploadResponse;
    try {
      resp = await client.prepareUpload(ownAnnounce, files);
    } catch (err) {
      session.status = 'failed';
      this.notifyChange(session);
      console.error('[TransferManager] prepare-upload failed:', JSON.stringify(err));
      return;
    }

    session.tokens = resp.files;
    session.status = 'transferring';
    this.notifyChange(session);

    // Step 2 – upload each file
    let allOk = true;
    for (const f of files) {
      const token = resp.files[f.id];
      if (!token) {
        allOk = false;
        continue;
      }

      try {
        const ok = await client.uploadFile(session.sessionId, f.id, token, f.uri);
        if (ok) {
          session.progress[f.id] = 100;
          session.transferredBytes += f.size;
        } else {
          allOk = false;
          session.progress[f.id] = -1; // mark error
        }
      } catch (err) {
        allOk = false;
        session.progress[f.id] = -1;
        console.error('[TransferManager] upload error:', JSON.stringify(err));
      }

      this.notifyProgress(session);
    }

    session.status = allOk ? 'completed' : 'failed';
    this.notifyChange(session);
  }

  /*
   * Called by HttpServer when a remote device wants to send us files.
   */
  createReceiveSession: PrepareCallback = (session: TransferSession) => {
    this.sessions.set(session.sessionId, session);
    this.notifyChange(session);
  };

  /*
   * Called by HttpServer when a file chunk has been saved.
   */
  onFileSaved: FileReceivedCallback = (sessionId: string, fileId: string, _savedPath: string) => {
    const session = this.sessions.get(sessionId);
    if (session) {
      session.progress[fileId] = 100;
      session.transferredBytes += (session.fileSizes[fileId] || 0);
      this.notifyProgress(session);

      // Check if all files transferred
      let allDone = true;
      const fileIds = Object.keys(session.tokens);
      for (const fid of fileIds) {
        if (session.progress[fid] < 100) {
          allDone = false;
          break;
        }
      }
      if (allDone) {
        session.status = 'completed';
        this.notifyChange(session);
      }
    }
  };

  /*
   * Called by HttpServer when transfer is cancelled.
   */
  onTransferCancelled: CancelCallback = (sessionId: string) => {
    const session = this.sessions.get(sessionId);
    if (session) {
      session.status = 'failed';
      this.notifyChange(session);
    }
  };

  /*
   * Accept an incoming transfer (UI action).
   */
  acceptSession(sessionId: string): void {
    const session = this.sessions.get(sessionId);
    if (session) {
      session.status = 'transferring';
      this.notifyChange(session);
    }
  }

  /*
   * Decline an incoming transfer.
   */
  declineSession(sessionId: string): void {
    // In MVP we just mark it failed; full impl would cancel via API
    const session = this.sessions.get(sessionId);
    if (session) {
      session.status = 'failed';
      this.notifyChange(session);
    }
  }

  clearCompleted(): void {
    const toRemove: string[] = [];
    this.sessions.forEach((s, id) => {
      if (s.status === 'completed' || s.status === 'failed') {
        toRemove.push(id);
      }
    });
    for (const id of toRemove) {
      this.sessions.delete(id);
    }
  }

  private notifyChange(session: TransferSession): void {
    if (this.onSessionChange) {
      this.onSessionChange(session);
    }
  }

  private notifyProgress(session: TransferSession): void {
    if (this.onProgress) {
      this.onProgress(session);
    }
  }
}
