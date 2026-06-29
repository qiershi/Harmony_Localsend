import { router } from '@kit.ArkUI';
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';

import {
  DeviceInfo, FileInfo, TransferSession,
  formatFileSize, generateUuid
} from '../model/Models';
import { discoveryService, transferManager } from '../service/ServiceLocator';
import { HttpServerService } from '../service/HttpServerService';
import { HttpClient } from '../network/HttpClient';

const TAG = 'LocalSend';

@Entry
@Component
struct Index {
  // ── Tab ──
  @State currentTab: number = 0;
  private tabTitles: string[] = ['发送', '接收'];

  // ── Own device ──
  @State ownIp: string = '0.0.0.0';
  @State ownAlias: string = 'HarmonyOS';
  @State ownFingerprint: string = '';

  // ── Discovery ──
  @State deviceList: DeviceInfo[] = [];
  @State discoveryRunning: boolean = false;

  // ── Manual device entry ──
  @State manualIp: string = '';
  @State manualDevices: DeviceInfo[] = [];
  @State showManualInput: boolean = false;

  // ── File selection ──
  @State selectedFiles: FileInfo[] = [];

  // ── Transfer sessions ──
  @State sessions: TransferSession[] = [];
  @State pendingReceive: TransferSession[] = [];

  // ── Services ──
  private httpServer: HttpServerService | null = null;

  aboutToAppear(): void {
    // Init own device info
    const own = discoveryService.ownInfo;
    this.ownAlias = own.alias;
    this.ownFingerprint = own.fingerprint;

    // Listen for discovered devices
    discoveryService.onDevicesChanged((devices: DeviceInfo[]) => {
      this.deviceList = devices;
    });

    // Listen for transfer session changes
    transferManager.onSessionChanged((session: TransferSession) => {
      this.refreshSessions();
    });
    transferManager.onProgressChanged((_session: TransferSession) => {
      this.refreshSessions();
    });

    // Start discovery
    this.startServices();
  }

  aboutToDisappear(): void {
    this.stopServices();
  }

  async startServices(): Promise<void> {
    // Start HTTP server
    const saveDir = getContext().filesDir + '/downloads';
    // ensure download dir exists
    try {
      fs.mkdirSync(saveDir);
    } catch (_) {
      // might already exist
    }

    this.httpServer = new HttpServerService(discoveryService.ownInfo, saveDir);
    this.httpServer.setCallbacks(
      transferManager.createReceiveSession,
      transferManager.onFileSaved,
      transferManager.onTransferCancelled
    );

    await this.httpServer.start();

    // Start UDP discovery
    await discoveryService.start();
    this.ownIp = discoveryService.ownInfo.ip;
    this.discoveryRunning = true;
  }

  async stopServices(): Promise<void> {
    await discoveryService.stop();
    this.discoveryRunning = false;

    if (this.httpServer) {
      await this.httpServer.stop();
      this.httpServer = null;
    }
  }

  refreshSessions(): void {
    const all = transferManager.getSessions();
    this.sessions = all;

    const pending: TransferSession[] = [];
    for (const s of all) {
      if (s.direction === 'receive' && s.status === 'pending') {
        pending.push(s);
      }
    }
    this.pendingReceive = pending;
  }

  // ── Actions ──

  pickFiles(): void {
    try {
      const docPicker = new picker.DocumentViewPicker();
      docPicker.select({
        maxSelectNumber: 10
      }).then((uris: string[]) => {
        if (!uris || uris.length === 0) {
          return;
        }
        const files: FileInfo[] = [];
        for (const uri of uris) {
          try {
            const stat = fs.statSync(uri);
            const name = uri.substring(uri.lastIndexOf('/') + 1);
            const ext = name.substring(name.lastIndexOf('.') + 1).toLowerCase();
            const mime = this.guessMime(ext);
            const file = new FileInfo(
              'file-' + Date.now() + '-' + Math.random().toString(36).substring(2, 6),
              name,
              stat.size,
              mime,
              uri
            );
            files.push(file);
          } catch (e) {
            console.error(TAG, 'stat file error:', JSON.stringify(e));
          }
        }
        this.selectedFiles = files;
      }).catch((err: Error) => {
        console.error(TAG, 'pick file error:', err.message);
      });
    } catch (e) {
      console.error(TAG, 'picker not available:', JSON.stringify(e));
    }
  }

  removeFile(fileId: string): void {
    this.selectedFiles = this.selectedFiles.filter((f) => f.id !== fileId);
  }

  sendToDevice(device: DeviceInfo): void {
    if (this.selectedFiles.length === 0) {
      return;
    }

    const own = discoveryService.ownInfo;
    transferManager.sendFiles(own, device, this.selectedFiles);

    // Navigate to progress page
    const active = transferManager.getSessions();
    const sending = active.filter((s) => s.device.fingerprint === device.fingerprint && s.direction === 'send');
    if (sending.length > 0) {
      router.pushUrl({
        url: 'pages/ProgressPage',
        params: { sessionId: sending[sending.length - 1].sessionId }
      });
    }
  }

  acceptReceive(sessionId: string): void {
    transferManager.acceptSession(sessionId);
    router.pushUrl({
      url: 'pages/ProgressPage',
      params: { sessionId: sessionId }
    });
  }

  declineReceive(sessionId: string): void {
    transferManager.declineSession(sessionId);
  }

  addManualDevice(): void {
    const ip = this.manualIp.trim();
    if (ip.length === 0) {
      return;
    }

    // Check duplicates
    for (const d of this.manualDevices) {
      if (d.ip === ip) {
        return;
      }
    }
    for (const d of this.deviceList) {
      if (d.ip === ip) {
        return;
      }
    }

    const dev = new DeviceInfo();
    dev.alias = ip;
    dev.fingerprint = 'manual-' + ip;
    dev.ip = ip;
    dev.port = 53317;
    dev.deviceModel = 'Manual';
    dev.deviceType = 'desktop';

    this.manualDevices = this.manualDevices.concat([dev]);
    this.manualIp = '';
    this.showManualInput = false;
  }

  removeManualDevice(fingerprint: string): void {
    const filtered: DeviceInfo[] = [];
    for (const d of this.manualDevices) {
      if (d.fingerprint !== fingerprint) {
        filtered.push(d);
      }
    }
    this.manualDevices = filtered;
  }

  getAllDevices(): DeviceInfo[] {
    return this.deviceList.concat(this.manualDevices);
  }

  // ── Helpers ──

  getFileCount(session: TransferSession): number {
    return Object.keys(session.tokens).length;
  }

  getTotalSize(session: TransferSession): number {
    const fileIds = Object.keys(session.tokens);
    let total = 0;
    for (const fid of fileIds) {
      total += session.fileSizes[fid] || 0;
    }
    return total;
  }

  getStatusText(session: TransferSession): string {
    if (session.status === 'completed') {
      return '已完成';
    }
    if (session.status === 'failed') {
      return '失败';
    }
    if (session.status === 'transferring') {
      return '传输中...';
    }
    return '等待中';
  }

  guessMime(ext: string): string {
    const map: Record<string, string> = {
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'png': 'image/png',
      'gif': 'image/gif',
      'bmp': 'image/bmp',
      'webp': 'image/webp',
      'pdf': 'application/pdf',
      'doc': 'application/msword',
      'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'xls': 'application/vnd.ms-excel',
      'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'ppt': 'application/vnd.ms-powerpoint',
      'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      'txt': 'text/plain',
      'json': 'application/json',
      'xml': 'application/xml',
      'html': 'text/html',
      'css': 'text/css',
      'js': 'application/javascript',
      'zip': 'application/zip',
      'rar': 'application/x-rar-compressed',
      '7z': 'application/x-7z-compressed',
      'mp3': 'audio/mpeg',
      'mp4': 'video/mp4',
      'avi': 'video/x-msvideo',
      'mov': 'video/quicktime',
      'apk': 'application/vnd.android.package-archive'
    };
    return map[ext] || 'application/octet-stream';
  }

  deviceIcon(type: string): string {
    if (type === 'desktop' || type === 'laptop') {
      return '💻';
    }
    if (type === 'tablet') {
      return '📋';
    }
    return '📱';
  }

  // ── UI Builders ──

  build() {
    Column() {
      // App title bar
      Row() {
        Text('LocalSend')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1a1a1a')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 16, bottom: 8 })
      .backgroundColor('#ffffff')

      // Tab bar
      Row() {
        ForEach(this.tabTitles, (title: string, index: number) => {
          Text(title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.currentTab === index ? '#007AFF' : '#888888')
            .padding({ left: 20, right: 20, top: 10, bottom: 10 })
            .onClick(() => {
              this.currentTab = index;
            })
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor('#ffffff')
      .border({ width: { bottom: 1 }, color: '#e8e8e8' })

      // Tab content
      if (this.currentTab === 0) {
        this.SendTab()
      } else {
        this.ReceiveTab()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#f5f5f5')
  }

  @Builder
  SendTab() {
    Scroll() {
      Column() {
        // ── Own device card ──
        this.OwnDeviceCard()

        // ── File picker section ──
        Column() {
          Row() {
            Text('选择文件')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#666666')
          }
          .width('100%')
          .padding({ left: 4, bottom: 8 })

          // Pick button
          Button() {
            Row() {
              Text('+')
                .fontSize(20)
                .fontColor('#007AFF')
                .margin({ right: 8 })
              Text('添加文件')
                .fontSize(15)
                .fontColor('#007AFF')
            }
            .justifyContent(FlexAlign.Center)
          }
          .width('100%')
          .height(44)
          .backgroundColor('#f0f6ff')
          .borderRadius(10)
          .border({ width: 1, color: '#cce0ff', style: BorderStyle.Dashed })
          .onClick(() => {
            this.pickFiles();
          })

          // Selected file list
          if (this.selectedFiles.length > 0) {
            Column() {
              ForEach(this.selectedFiles, (file: FileInfo) => {
                Row() {
                  Column() {
                    Text(file.fileName)
                      .fontSize(14)
                      .fontColor('#333333')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(formatFileSize(file.size))
                      .fontSize(12)
                      .fontColor('#999999')
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  Text('✕')
                    .fontSize(16)
                    .fontColor('#cccccc')
                    .onClick(() => {
                      this.removeFile(file.id);
                    })
                }
                .width('100%')
                .padding(12)
                .backgroundColor('#ffffff')
                .borderRadius(8)
                .margin({ top: 6 })
              })
            }
            .margin({ top: 8 })
          }
        }
        .width('100%')
        .padding(16)
        .backgroundColor('#ffffff')
        .borderRadius(12)
        .margin({ top: 12, left: 16, right: 16 })

        // ── Device list ──
        Column() {
          Row() {
            Text('附近设备')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#666666')
          }
          .width('100%')
          .padding({ left: 4, bottom: 10 })

          // Manual add button
          if (!this.showManualInput) {
            Row() {
              Text('+')
                .fontSize(18)
                .fontColor('#007AFF')
                .margin({ right: 6 })
              Text('手动添加设备（输入IP）')
                .fontSize(13)
                .fontColor('#007AFF')
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 10, bottom: 10 })
            .backgroundColor('#f0f6ff')
            .borderRadius(8)
            .border({ width: 1, color: '#cce0ff', style: BorderStyle.Dashed })
            .margin({ bottom: 8 })
            .onClick(() => {
              this.showManualInput = true;
            })
          } else {
            Column() {
              Row() {
                TextInput({ placeholder: '输入设备IP地址，如 192.168.1.100' })
                  .fontSize(13)
                  .layoutWeight(1)
                  .height(36)
                  .backgroundColor('#f5f5f5')
                  .borderRadius(6)
                  .onChange((value: string) => {
                    this.manualIp = value;
                  })

                Button('添加')
                  .fontSize(13)
                  .height(36)
                  .backgroundColor('#007AFF')
                  .fontColor('#ffffff')
                  .borderRadius(6)
                  .margin({ left: 8 })
                  .onClick(() => {
                    this.addManualDevice();
                  })

                Button('取消')
                  .fontSize(13)
                  .height(36)
                  .backgroundColor('#f5f5f5')
                  .fontColor('#999999')
                  .borderRadius(6)
                  .margin({ left: 6 })
                  .onClick(() => {
                    this.showManualInput = false;
                    this.manualIp = '';
                  })
              }
              .width('100%')
              .margin({ bottom: 8 })
            }
          }

          if (this.getAllDevices().length === 0) {
            Column() {
              Text('正在搜索设备...')
                .fontSize(14)
                .fontColor('#bbbbbb')
                .margin({ top: 20, bottom: 20 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)
          } else {
            ForEach(this.getAllDevices(), (device: DeviceInfo) => {
              Row() {
                // Device icon
                Text(this.deviceIcon(device.deviceType))
                  .fontSize(28)
                  .margin({ right: 12 })

                // Device info
                Column() {
                  Text(device.alias)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#333333')
                  Text(device.deviceModel + '  ·  ' + device.ip)
                    .fontSize(12)
                    .fontColor('#999999')
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                // Send arrow
                Text('发送')
                  .fontSize(13)
                  .fontColor(this.selectedFiles.length > 0 ? '#007AFF' : '#cccccc')
                  .fontWeight(FontWeight.Medium)
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 12, bottom: 12 })
              .backgroundColor('#ffffff')
              .borderRadius(10)
              .margin({ top: 6 })
              .onClick(() => {
                if (this.selectedFiles.length > 0) {
                  this.sendToDevice(device);
                }
              })
            }, (device: DeviceInfo) => device.fingerprint)
          }
        }
        .width('100%')
        .padding(16)
        .backgroundColor('#ffffff')
        .borderRadius(12)
        .margin({ top: 12, left: 16, right: 16, bottom: 24 })
      }
    }
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Off)
    .layoutWeight(1)
  }

  @Builder
  ReceiveTab() {
    Scroll() {
      Column() {
        // ── Listening status ──
        Column() {
          Text(this.discoveryRunning ? '🟢' : '🔴')
            .fontSize(40)
            .margin({ bottom: 8 })
          Text(this.discoveryRunning ? '等待接收文件...' : '服务未运行')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#333333')
          Text('设备在同一局域网内可以发现本机')
            .fontSize(12)
            .fontColor('#999999')
            .margin({ top: 4 })
        }
        .width('100%')
        .padding({ top: 24, bottom: 24 })
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('#ffffff')
        .borderRadius(12)
        .margin({ top: 12, left: 16, right: 16 })

        // ── Own device info ──
        this.OwnDeviceCard()

        // ── Pending incoming transfers ──
        if (this.pendingReceive.length > 0) {
          Column() {
            Row() {
              Text('接收请求')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#666666')
            }
            .width('100%')
            .padding({ left: 4, bottom: 10 })

            ForEach(this.pendingReceive, (session: TransferSession) => {
              Column() {
                Row() {
                  Text('📱')
                    .fontSize(24)
                    .margin({ right: 10 })
                  Column() {
                    Text(session.device.alias || 'Unknown')
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#333333')

                    Text(this.getFileCount(session) + ' 个文件  ·  ' + formatFileSize(this.getTotalSize(session)))
                      .fontSize(12)
                      .fontColor('#999999')
                      .margin({ top: 2 })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                }
                .width('100%')

                Row() {
                  Button('拒绝')
                    .fontSize(13)
                    .backgroundColor('#f5f5f5')
                    .fontColor('#999999')
                    .height(32)
                    .borderRadius(16)
                    .onClick(() => {
                      this.declineReceive(session.sessionId);
                    })

                  Button('接受')
                    .fontSize(13)
                    .backgroundColor('#007AFF')
                    .fontColor('#ffffff')
                    .height(32)
                    .borderRadius(16)
                    .margin({ left: 12 })
                    .onClick(() => {
                      this.acceptReceive(session.sessionId);
                    })
                }
                .width('100%')
                .justifyContent(FlexAlign.End)
                .margin({ top: 10 })
              }
              .width('100%')
              .padding(14)
              .backgroundColor('#ffffff')
              .borderRadius(10)
              .margin({ top: 6 })
            })
          }
          .width('100%')
          .padding(16)
          .backgroundColor('#ffffff')
          .borderRadius(12)
          .margin({ top: 12, left: 16, right: 16 })
        }

        // ── Recent transfers ──
        if (this.sessions.length > 0) {
          Column() {
            Row() {
              Text('传输记录')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#666666')
            }
            .width('100%')
            .padding({ left: 4, bottom: 10 })

            ForEach(this.sessions, (session: TransferSession) => {
              Row() {
                Text(session.direction === 'send' ? '↑' : '↓')
                  .fontSize(18)
                  .fontColor(session.direction === 'send' ? '#34C759' : '#007AFF')
                  .margin({ right: 10 })

                Column() {
                  Text(session.device.alias || 'Unknown')
                    .fontSize(14)
                    .fontColor('#333333')

                  Text(this.getFileCount(session) + ' 个文件  ·  ' + this.getStatusText(session))
                    .fontSize(12)
                    .fontColor('#999999')
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                if (session.status === 'completed') {
                  Text('✓')
                    .fontSize(16)
                    .fontColor('#34C759')
                } else if (session.status === 'failed') {
                  Text('✗')
                    .fontSize(16)
                    .fontColor('#FF3B30')
                }
              }
              .width('100%')
              .padding(12)
              .backgroundColor('#ffffff')
              .borderRadius(8)
              .margin({ top: 4 })
              .onClick(() => {
                if (session.status === 'transferring') {
                  router.pushUrl({
                    url: 'pages/ProgressPage',
                    params: { sessionId: session.sessionId }
                  });
                }
              })
            })
          }
          .width('100%')
          .padding(16)
          .backgroundColor('#ffffff')
          .borderRadius(12)
          .margin({ top: 12, left: 16, right: 16, bottom: 24 })
        }
      }
    }
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Off)
    .layoutWeight(1)
  }

  @Builder
  OwnDeviceCard() {
    Column() {
      Row() {
        Text('📱')
          .fontSize(24)
          .margin({ right: 10 })
        Column() {
          Text(this.ownAlias)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#333333')
          Text('IP: ' + this.ownIp + '  ·  ' + this.ownFingerprint.substring(0, 8) + '...')
            .fontSize(12)
            .fontColor('#999999')
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor('#ffffff')
    .borderRadius(12)
    .margin({ top: 12, left: 16, right: 16 })
  }
}
