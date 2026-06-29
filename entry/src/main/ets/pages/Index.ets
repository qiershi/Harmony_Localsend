import { router } from '@kit.ArkUI';
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';

import {
  DeviceInfo, FileInfo, TransferSession,
  formatFileSize
} from '../model/Models';
import { discoveryService, transferManager } from '../service/ServiceLocator';
import { HttpServerService } from '../service/HttpServerService';

const TAG = 'LocalSend';

// ═══════════════════════════════════════════
//  TEXT INPUT DIALOG
// ═══════════════════════════════════════════

@Entry
@Component
struct Index {
  // ── Tab ──
  @State currentTab: number = 0; // 0=接收, 1=发送, 2=设置

  // ── Own device ──
  @State ownIp: string = '0.0.0.0';
  @State ownAlias: string = 'HarmonyOS';
  @State ownFingerprint: string = '';

  // ── Discovery ──
  @State deviceList: DeviceInfo[] = [];
  @State discoveryRunning: boolean = false;

  // ── Manual device ──
  @State manualIp: string = '';
  @State manualDevices: DeviceInfo[] = [];
  @State showManualInput: boolean = false;

  // ── Send tab ──
  @State selectedFiles: FileInfo[] = [];
  @State sendFileType: string = 'file'; // 'file' | 'media' | 'text'

  // ── Text send dialog ──
  @State showTextDialog: boolean = false;
  @State dialogTextContent: string = '';
  @State dialogTextFileName: string = '';

  // ── Sessions ──
  @State sessions: TransferSession[] = [];
  @State pendingReceive: TransferSession[] = [];

  // ── Settings ──
  @State settingsAlias: string = 'HarmonyOS';
  @State settingsSaveDir: string = '';

  // ── Services ──
  private httpServer: HttpServerService | null = null;

  aboutToAppear(): void {
    const own = discoveryService.ownInfo;
    this.ownAlias = own.alias;
    this.ownFingerprint = own.fingerprint;
    this.settingsAlias = own.alias;

    discoveryService.onDevicesChanged((devices: DeviceInfo[]) => {
      this.deviceList = devices;
    });

    transferManager.onSessionChanged((_session: TransferSession) => {
      this.refreshSessions();
    });
    transferManager.onProgressChanged((_session: TransferSession) => {
      this.refreshSessions();
    });

    this.startServices();
  }

  aboutToDisappear(): void {
    this.stopServices();
  }

  async startServices(): Promise<void> {
    const saveDir = getContext().filesDir + '/downloads';
    this.settingsSaveDir = saveDir;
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

  // ── Send: file type actions ──

  onSelectFileType(type: string): void {
    this.sendFileType = type;
    if (type === 'file') {
      this.pickFiles();
    } else if (type === 'media') {
      this.pickMediaFiles();
    } else if (type === 'text') {
      this.showTextDialog = true;
    }
  }

  pickFiles(): void {
    try {
      const docPicker = new picker.DocumentViewPicker();
      docPicker.select({
        maxSelectNumber: 10
      }).then((uris: string[]) => {
        this.addPickedFiles(uris);
      }).catch((err: Error) => {
        console.error(TAG, 'pick file error:', err.message);
      });
    } catch (e) {
      console.error(TAG, 'picker not available:', JSON.stringify(e));
    }
  }

  pickMediaFiles(): void {
    // Use common media extensions to filter
    try {
      const docPicker = new picker.DocumentViewPicker();
      docPicker.select({
        maxSelectNumber: 10
      }).then((uris: string[]) => {
        this.addPickedFiles(uris);
      }).catch((err: Error) => {
        console.error(TAG, 'pick media error:', err.message);
      });
    } catch (e) {
      console.error(TAG, 'media picker not available:', JSON.stringify(e));
    }
  }

  addPickedFiles(uris: string[]): void {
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
  }

  finishTextSend(content: string, fileName: string): void {
    const trimmed = content.trim();
    if (trimmed.length === 0) {
      return;
    }
    const finalName = fileName.trim().length > 0 ? fileName.trim() : 'message.txt';
    const name = finalName.indexOf('.') >= 0 ? finalName : finalName + '.txt';

    // Write text to temp file
    try {
      const tmpPath = getContext().cacheDir + '/' + name;
      const file = fs.openSync(tmpPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, trimmed);
      fs.closeSync(file);

      const stat = fs.statSync(tmpPath);
      const fileInfo = new FileInfo(
        'text-' + Date.now(),
        name,
        stat.size,
        'text/plain',
        tmpPath
      );

      this.selectedFiles = this.selectedFiles.concat([fileInfo]);
    } catch (e) {
      console.error(TAG, 'write text file error:', JSON.stringify(e));
    }
  }

  removeFile(fileId: string): void {
    const filtered: FileInfo[] = [];
    for (const f of this.selectedFiles) {
      if (f.id !== fileId) {
        filtered.push(f);
      }
    }
    this.selectedFiles = filtered;
  }

  // ── Send: device actions ──

  sendToDevice(device: DeviceInfo): void {
    if (this.selectedFiles.length === 0) {
      return;
    }

    const own = discoveryService.ownInfo;
    transferManager.sendFiles(own, device, this.selectedFiles);

    const active = transferManager.getSessions();
    const sending: TransferSession[] = [];
    for (const s of active) {
      if (s.device.fingerprint === device.fingerprint && s.direction === 'send') {
        sending.push(s);
      }
    }
    if (sending.length > 0) {
      router.pushUrl({
        url: 'pages/ProgressPage',
        params: { sessionId: sending[sending.length - 1].sessionId }
      });
    }
  }

  addManualDevice(): void {
    const ip = this.manualIp.trim();
    if (ip.length === 0) {
      return;
    }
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

  getAllDevices(): DeviceInfo[] {
    return this.deviceList.concat(this.manualDevices);
  }

  // ── Receive: session actions ──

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

  // ── Settings actions ──

  saveSettings(): void {
    const alias = this.settingsAlias.trim();
    if (alias.length > 0) {
      this.ownAlias = alias;
      discoveryService.ownInfo.alias = alias;
    }
  }

  pickSaveDir(): void {
    try {
      const docPicker = new picker.DocumentViewPicker();
      docPicker.select().then((uris: string[]) => {
        if (uris && uris.length > 0) {
          // Use the parent directory of the selected file as save dir
          const uri = uris[0];
          const lastSlash = uri.lastIndexOf('/');
          if (lastSlash > 0) {
            this.settingsSaveDir = uri.substring(0, lastSlash);
          } else {
            this.settingsSaveDir = uri;
          }
        }
      }).catch((err: Error) => {
        console.error(TAG, 'pick dir error:', err.message);
      });
    } catch (e) {
      console.error(TAG, 'dir picker error:', JSON.stringify(e));
    }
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

  getFileTypeLabel(type: string): string {
    if (type === 'file') {
      return '文件';
    }
    if (type === 'media') {
      return '媒体';
    }
    return '文本';
  }

  // ═══════════════════════════════════════════
  //  TEXT INPUT DIALOG BUILDER
  // ═══════════════════════════════════════════

  @Builder
  TextInputDialogBuilder() {
    Column() {
      Text('📝 发送文本')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1a1a1a')
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ bottom: 16 })

      Text('文本内容')
        .fontSize(13)
        .fontColor('#666666')
        .width('100%')
        .margin({ bottom: 6 })

      TextArea({ placeholder: '请输入要发送的文本内容...' })
        .fontSize(14)
        .height(120)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .padding(10)
        .onChange((value: string) => {
          this.dialogTextContent = value;
        })

      Text('文件名（可选）')
        .fontSize(13)
        .fontColor('#666666')
        .width('100%')
        .margin({ top: 12, bottom: 6 })

      TextInput({ placeholder: '默认为 message.txt' })
        .fontSize(14)
        .height(38)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .padding({ left: 10, right: 10 })
        .onChange((value: string) => {
          this.dialogTextFileName = value;
        })

      Row() {
        Button('取消')
          .fontSize(14)
          .height(40)
          .backgroundColor('#f5f5f5')
          .fontColor('#999999')
          .borderRadius(20)
          .layoutWeight(1)
          .onClick(() => {
            this.showTextDialog = false;
            this.dialogTextContent = '';
            this.dialogTextFileName = '';
          })

        Button('确定')
          .fontSize(14)
          .height(40)
          .backgroundColor('#007AFF')
          .fontColor('#ffffff')
          .borderRadius(20)
          .layoutWeight(1)
          .margin({ left: 12 })
          .onClick(() => {
            this.showTextDialog = false;
            this.finishTextSend(this.dialogTextContent, this.dialogTextFileName);
            this.dialogTextContent = '';
            this.dialogTextFileName = '';
          })
      }
      .width('100%')
      .margin({ top: 20 })
    }
    .padding(20)
    .width('100%')
  }

  // ═══════════════════════════════════════════
  //  UI BUILD
  // ═══════════════════════════════════════════

  build() {
    Stack() {
      Column() {
        // ── Content area ──
        if (this.currentTab === 0) {
          this.ReceiveTab()
        } else if (this.currentTab === 1) {
          this.SendTab()
        } else {
          this.SettingsTab()
        }

        // ── Bottom tab bar ──
        Row() {
          // 接收
          Column() {
            Text('📥')
              .fontSize(22)
              .margin({ bottom: 2 })
            Text('接收')
              .fontSize(11)
              .fontColor(this.currentTab === 0 ? '#007AFF' : '#999999')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Center)
          .padding({ top: 8, bottom: 8 })
          .onClick(() => {
            this.currentTab = 0;
          })

          // 发送
          Column() {
            Text('📤')
              .fontSize(22)
              .margin({ bottom: 2 })
            Text('发送')
              .fontSize(11)
              .fontColor(this.currentTab === 1 ? '#007AFF' : '#999999')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Center)
          .padding({ top: 8, bottom: 8 })
          .onClick(() => {
            this.currentTab = 1;
          })

          // 设置
          Column() {
            Text('⚙️')
              .fontSize(22)
              .margin({ bottom: 2 })
            Text('设置')
              .fontSize(11)
              .fontColor(this.currentTab === 2 ? '#007AFF' : '#999999')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Center)
          .padding({ top: 8, bottom: 8 })
          .onClick(() => {
            this.currentTab = 2;
          })
        }
        .width('100%')
        .backgroundColor('#ffffff')
        .border({ width: { top: 1 }, color: '#e8e8e8' })
        .padding({ bottom: 4 })
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#f5f5f5')

      // ── Text input dialog overlay ──
      if (this.showTextDialog) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('rgba(0,0,0,0.4)')
          .onClick(() => {
            this.showTextDialog = false;
            this.dialogTextContent = '';
            this.dialogTextFileName = '';
          })

        Column() {
          this.TextInputDialogBuilder()
        }
        .width('85%')
        .backgroundColor(Color.White)
        .borderRadius(16)
        .clip(true)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#f5f5f5')
  }

  // ═══════════════════════════════════════════
  //  RECEIVE TAB
  // ═══════════════════════════════════════════

  @Builder
  ReceiveTab() {
    Column() {
      // Status bar
      Row() {
        Text(this.discoveryRunning ? '🟢 监听中' : '🔴 已停止')
          .fontSize(12)
          .fontColor(this.discoveryRunning ? '#34C759' : '#FF3B30')
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ top: 16, bottom: 8 })

      // Centered logo area
      Column() {
        // Logo
        Text('📡')
          .fontSize(64)
          .margin({ bottom: 16 })

        // Device alias
        Text(this.ownAlias)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1a1a1a')
          .margin({ bottom: 8 })

        // Device info
        Text('IP: ' + this.ownIp)
          .fontSize(13)
          .fontColor('#888888')
          .margin({ bottom: 4 })

        Text('ID: ' + this.ownFingerprint.substring(0, 8) + '...')
          .fontSize(12)
          .fontColor('#bbbbbb')

        // Version
        Text('LocalSend v2.0  ·  HarmonyOS')
          .fontSize(11)
          .fontColor('#cccccc')
          .margin({ top: 12 })
      }
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .width('100%')

      // ── Pending receive requests (only shows when receiving) ──
      if (this.pendingReceive.length > 0) {
        Column() {
          ForEach(this.pendingReceive, (session: TransferSession) => {
            Column() {
              // Sender info
              Row() {
                Text('📱')
                  .fontSize(22)
                  .margin({ right: 10 })
                Column() {
                  Text(session.device.alias || 'Unknown')
                    .fontSize(14)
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

              // Accept / Decline
              Row() {
                Button('拒绝')
                  .fontSize(13)
                  .backgroundColor('#f5f5f5')
                  .fontColor('#999999')
                  .height(34)
                  .borderRadius(17)
                  .layoutWeight(1)
                  .onClick(() => {
                    this.declineReceive(session.sessionId);
                  })

                Button('接受')
                  .fontSize(13)
                  .backgroundColor('#007AFF')
                  .fontColor('#ffffff')
                  .height(34)
                  .borderRadius(17)
                  .layoutWeight(1)
                  .margin({ left: 12 })
                  .onClick(() => {
                    this.acceptReceive(session.sessionId);
                  })
              }
              .width('100%')
              .margin({ top: 10 })
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#ffffff')
            .borderRadius(12)
            .margin({ bottom: 8 })
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 16 })
      }

      // Hint text when idle
      if (this.pendingReceive.length === 0) {
        Text(this.discoveryRunning ? '等待其他设备发送文件...' : '服务未运行')
          .fontSize(12)
          .fontColor('#cccccc')
          .margin({ bottom: 16 })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#f5f5f5')
  }

  // ═══════════════════════════════════════════
  //  SEND TAB
  // ═══════════════════════════════════════════

  @Builder
  SendTab() {
    Column() {
      Scroll() {
        Column() {
          // ── File type selector ──
          Column() {
            Row() {
              Text('选择发送类型')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#666666')
            }
            .width('100%')
            .padding({ left: 4, bottom: 10 })

            Row() {
              // 文件
              Column() {
                Text('📄')
                  .fontSize(28)
                  .margin({ bottom: 4 })
                Text('文件')
                  .fontSize(12)
                  .fontColor(this.sendFileType === 'file' ? '#007AFF' : '#888888')
              }
              .width(72)
              .height(72)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .backgroundColor(this.sendFileType === 'file' ? '#e8f4ff' : '#f5f5f5')
              .borderRadius(12)
              .border({ width: this.sendFileType === 'file' ? 2 : 0, color: '#007AFF' })
              .onClick(() => {
                this.onSelectFileType('file');
              })

              // 媒体
              Column() {
                Text('🎬')
                  .fontSize(28)
                  .margin({ bottom: 4 })
                Text('媒体')
                  .fontSize(12)
                  .fontColor(this.sendFileType === 'media' ? '#007AFF' : '#888888')
              }
              .width(72)
              .height(72)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .backgroundColor(this.sendFileType === 'media' ? '#e8f4ff' : '#f5f5f5')
              .borderRadius(12)
              .border({ width: this.sendFileType === 'media' ? 2 : 0, color: '#007AFF' })
              .margin({ left: 12 })
              .onClick(() => {
                this.onSelectFileType('media');
              })

              // 文本
              Column() {
                Text('📝')
                  .fontSize(28)
                  .margin({ bottom: 4 })
                Text('文本')
                  .fontSize(12)
                  .fontColor(this.sendFileType === 'text' ? '#007AFF' : '#888888')
              }
              .width(72)
              .height(72)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .backgroundColor(this.sendFileType === 'text' ? '#e8f4ff' : '#f5f5f5')
              .borderRadius(12)
              .border({ width: this.sendFileType === 'text' ? 2 : 0, color: '#007AFF' })
              .margin({ left: 12 })
              .onClick(() => {
                this.onSelectFileType('text');
              })
            }
            .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor('#ffffff')
          .borderRadius(12)
          .margin({ top: 12, left: 16, right: 16 })

          // ── Selected files ──
          if (this.selectedFiles.length > 0) {
            Column() {
              Row() {
                Text('已选文件')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#666666')
              }
              .width('100%')
              .padding({ left: 4, bottom: 8 })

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
                    .padding({ left: 12, right: 4 })
                    .onClick(() => {
                      this.removeFile(file.id);
                    })
                }
                .width('100%')
                .padding(12)
                .backgroundColor('#ffffff')
                .borderRadius(8)
                .margin({ top: 6 })
              }, (file: FileInfo) => file.id)
            }
            .width('100%')
            .padding(16)
            .backgroundColor('#ffffff')
            .borderRadius(12)
            .margin({ top: 12, left: 16, right: 16 })
          }

          // ── Nearby devices ──
          Column() {
            Row() {
              Text('附近设备')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#666666')
            }
            .width('100%')
            .padding({ left: 4, bottom: 10 })

            // Manual add
            if (!this.showManualInput) {
              Row() {
                Text('+')
                  .fontSize(16)
                  .fontColor('#007AFF')
                  .margin({ right: 4 })
                Text('手动添加设备（输入IP）')
                  .fontSize(12)
                  .fontColor('#007AFF')
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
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
                  TextInput({ placeholder: '输入设备IP, 如 192.168.1.100' })
                    .fontSize(13)
                    .layoutWeight(1)
                    .height(36)
                    .backgroundColor('#f5f5f5')
                    .borderRadius(6)
                    .onChange((value: string) => {
                      this.manualIp = value;
                    })

                  Button('添加')
                    .fontSize(12)
                    .height(36)
                    .backgroundColor('#007AFF')
                    .fontColor('#ffffff')
                    .borderRadius(6)
                    .padding({ left: 10, right: 10 })
                    .margin({ left: 8 })
                    .onClick(() => {
                      this.addManualDevice();
                    })

                  Button('取消')
                    .fontSize(12)
                    .height(36)
                    .backgroundColor('#f5f5f5')
                    .fontColor('#999999')
                    .borderRadius(6)
                    .padding({ left: 10, right: 10 })
                    .margin({ left: 4 })
                    .onClick(() => {
                      this.showManualInput = false;
                      this.manualIp = '';
                    })
                }
                .width('100%')
                .margin({ bottom: 6 })
              }
            }

            // Device list
            if (this.getAllDevices().length === 0) {
              Column() {
                Text('正在搜索设备...')
                  .fontSize(13)
                  .fontColor('#bbbbbb')
                  .padding({ top: 16, bottom: 16 })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)
            } else {
              ForEach(this.getAllDevices(), (device: DeviceInfo) => {
                Row() {
                  Text(this.deviceIcon(device.deviceType))
                    .fontSize(26)
                    .margin({ right: 12 })

                  Column() {
                    Text(device.alias)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#333333')
                    Text(device.deviceModel + '  ·  ' + device.ip)
                      .fontSize(12)
                      .fontColor('#999999')
                      .margin({ top: 2 })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  Text('发送 →')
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
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#f5f5f5')
  }

  // ═══════════════════════════════════════════
  //  SETTINGS TAB
  // ═══════════════════════════════════════════

  @Builder
  SettingsTab() {
    Scroll() {
      Column() {
        // ── Device name ──
        Column() {
          Row() {
            Text('设备名称')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#333333')
          }
          .width('100%')
          .padding({ left: 4, bottom: 8 })

          Row() {
            TextInput({ text: this.settingsAlias })
              .fontSize(14)
              .layoutWeight(1)
              .height(42)
              .backgroundColor('#f5f5f5')
              .borderRadius(8)
              .padding({ left: 12, right: 12 })
              .onChange((value: string) => {
                this.settingsAlias = value;
              })

            Button('保存')
              .fontSize(13)
              .height(42)
              .backgroundColor('#007AFF')
              .fontColor('#ffffff')
              .borderRadius(8)
              .padding({ left: 16, right: 16 })
              .margin({ left: 10 })
              .onClick(() => {
                this.saveSettings();
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .backgroundColor('#ffffff')
        .borderRadius(12)
        .margin({ top: 12, left: 16, right: 16 })

        // ── Save directory ──
        Column() {
          Row() {
            Text('文件保存目录')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#333333')
          }
          .width('100%')
          .padding({ left: 4, bottom: 8 })

          Row() {
            Text(this.settingsSaveDir)
              .fontSize(12)
              .fontColor('#888888')
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .backgroundColor('#f5f5f5')
              .borderRadius(8)
          }
          .width('100%')

          Row() {
            Button('选择目录')
              .fontSize(13)
              .height(38)
              .backgroundColor('#f0f6ff')
              .fontColor('#007AFF')
              .borderRadius(8)
              .layoutWeight(1)
              .margin({ top: 8 })
              .onClick(() => {
                this.pickSaveDir();
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .backgroundColor('#ffffff')
        .borderRadius(12)
        .margin({ top: 12, left: 16, right: 16 })

        // ── About ──
        Column() {
          Row() {
            Text('关于')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#333333')
          }
          .width('100%')
          .padding({ left: 4, bottom: 8 })

          Column() {
            Text('LocalSend HarmonyOS')
              .fontSize(14)
              .fontColor('#333333')
              .margin({ bottom: 4 })
            Text('版本: 1.0')
              .fontSize(12)
              .fontColor('#999999')
              .margin({ bottom: 2 })
            Text('协议: LocalSend v2.0')
              .fontSize(12)
              .fontColor('#999999')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 4 })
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
}
