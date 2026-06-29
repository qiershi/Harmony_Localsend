import socket from '@ohos.net.socket';
import wifiManager from '@ohos.wifiManager';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  MULTICAST_ADDR, MULTICAST_PORT,
  DeviceInfo, AnnounceMessage,
  PROTOCOL_VERSION, HTTP_PORT, generateUuid
} from '../model/Models';

const ANNOUNCE_INTERVAL: number = 5000;    // announce every 5s
const CLEANUP_INTERVAL: number = 10000;    // cleanup every 10s
const STALE_TIMEOUT: number = 35000;       // remove after 35s of silence

interface UdpMessageEvent {
  message: ArrayBuffer;
  remoteInfo: socket.SocketRemoteInfo;
}

export class DiscoveryService {
  private udp: socket.UDPSocket | null = null;
  private devices: Map<string, DeviceInfo> = new Map();
  private announceTimer: number = -1;
  private cleanupTimer: number = -1;
  private running: boolean = false;
  private onChange: ((devices: DeviceInfo[]) => void) | null = null;

  readonly ownInfo: DeviceInfo;

  constructor() {
    this.ownInfo = new DeviceInfo();
    this.ownInfo.fingerprint = generateUuid();
    this.ownInfo.alias = 'HarmonyOS';
    this.ownInfo.deviceModel = 'HarmonyOS Phone';
    this.ownInfo.deviceType = 'mobile';
    this.ownInfo.port = HTTP_PORT;
  }

  onDevicesChanged(cb: (devices: DeviceInfo[]) => void): void {
    this.onChange = cb;
  }

  async start(): Promise<void> {
    if (this.running) {
      return;
    }

    await this.refreshOwnIp();

    this.udp = socket.constructUDPSocketInstance();

    // bind to the multicast port
    await this.udp.bind({ address: '0.0.0.0', port: MULTICAST_PORT, family: 1 });

    // NOTE: HarmonyOS UDPSocket does not support addMembership/setBroadcast.
    // Multicast group join and broadcast are not available in the current SDK.
    // Multicast packets may still be received if the OS network stack handles them.

    // handle incoming messages
    this.udp.on('message', (value: UdpMessageEvent) => {
      this.onMessage(value.message, value.remoteInfo);
    });

    this.running = true;

    // start periodic announce
    this.announceTimer = setInterval(() => {
      this.sendAnnounce();
    }, ANNOUNCE_INTERVAL);

    // start periodic cleanup
    this.cleanupTimer = setInterval(() => {
      this.cleanup();
    }, CLEANUP_INTERVAL);

    // immediate first announce
    this.sendAnnounce();

    console.info('[Discovery] started');
  }

  async stop(): Promise<void> {
    if (!this.running) {
      return;
    }
    this.running = false;

    if (this.announceTimer !== -1) {
      clearInterval(this.announceTimer);
      this.announceTimer = -1;
    }
    if (this.cleanupTimer !== -1) {
      clearInterval(this.cleanupTimer);
      this.cleanupTimer = -1;
    }

    if (this.udp) {
      try {
        this.udp.off('message');
        // NOTE: dropMembership not available in HarmonyOS UDPSocket
        await this.udp.close();
      } catch (e) {
        // ignore close errors
      }
      this.udp = null;
    }

    this.devices.clear();
    this.notify();
    console.info('[Discovery] stopped');
  }

  getDevices(): DeviceInfo[] {
    const list: DeviceInfo[] = [];
    this.devices.forEach((d) => {
      list.push(d);
    });
    return list;
  }

  // ── private ──

  private async refreshOwnIp(): Promise<void> {
    try {
      const info = wifiManager.getIpInfo();
      const ip = info.ipAddress;
      // ipAddress is a 32-bit integer in network byte order
      this.ownInfo.ip =
        ((ip >>> 24) & 0xFF) + '.' +
        ((ip >>> 16) & 0xFF) + '.' +
        ((ip >>> 8) & 0xFF) + '.' +
        (ip & 0xFF);
    } catch (_) {
      this.ownInfo.ip = '0.0.0.0';
    }
  }

  private onMessage(data: ArrayBuffer, remote: socket.SocketRemoteInfo): void {
    try {
      const text = buf2str(data);
      const msg: AnnounceMessage = JSON.parse(text) as AnnounceMessage;

      // ignore non-announce or self
      if (!msg.announce || msg.fingerprint === this.ownInfo.fingerprint) {
        return;
      }

      const dev = new DeviceInfo();
      dev.alias = msg.alias;
      dev.fingerprint = msg.fingerprint;
      dev.deviceModel = msg.deviceModel || '';
      dev.deviceType = msg.deviceType || 'mobile';
      dev.port = msg.port;
      dev.download = msg.download;
      dev.version = msg.version;
      dev.ip = remote.address;
      dev.lastSeen = Date.now();

      this.devices.set(dev.fingerprint, dev);
      this.notify();
    } catch (_) {
      // malformed packet — ignore
    }
  }

  private sendAnnounce(): void {
    if (!this.udp) {
      return;
    }

    const msg: AnnounceMessage = {
      alias: this.ownInfo.alias,
      version: PROTOCOL_VERSION,
      deviceModel: this.ownInfo.deviceModel,
      deviceType: this.ownInfo.deviceType,
      fingerprint: this.ownInfo.fingerprint,
      port: this.ownInfo.port,
      protocol: 'http',
      download: true,
      announce: true
    };

    const payload = JSON.stringify(msg);

    this.udp.send({
      data: payload,
      address: {
        address: MULTICAST_ADDR,
        port: MULTICAST_PORT,
        family: 1
      }
    }).catch((err: BusinessError) => {
      console.error('[Discovery] send failed:', JSON.stringify(err));
    });
  }

  private cleanup(): void {
    const now = Date.now();
    let removed = false;
    this.devices.forEach((d, fp) => {
      if (now - d.lastSeen > STALE_TIMEOUT) {
        this.devices.delete(fp);
        removed = true;
      }
    });
    if (removed) {
      this.notify();
    }
  }

  private notify(): void {
    if (this.onChange) {
      this.onChange(this.getDevices());
    }
  }
}

// ── helpers ──

function buf2str(buf: ArrayBuffer): string {
  const arr = new Uint8Array(buf);
  let s = '';
  for (let i = 0; i < arr.length; i++) {
    s += String.fromCharCode(arr[i]);
  }
  return s;
}
