import { router } from '@kit.ArkUI';
import { TransferSession, FileInfo, formatFileSize } from '../model/Models';
import { transferManager } from '../service/ServiceLocator';

@Entry
@Component
struct ProgressPage {
  private sessionId: string = '';
  @State session: TransferSession | null = null;
  @State progressText: string = '';
  @State showDone: boolean = false;

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, Object>;
    if (params && params['sessionId']) {
      this.sessionId = params['sessionId'] as string;
      this.refresh();
    }

    transferManager.onSessionChanged((_s: TransferSession) => {
      this.refresh();
    });
    transferManager.onProgressChanged((_s: TransferSession) => {
      this.refresh();
    });
  }

  refresh(): void {
    const s = transferManager.getSession(this.sessionId);
    if (s) {
      this.session = s;

      const fileIds = Object.keys(s.progress);
      let totalProgress = 0;
      let fileCount = fileIds.length || 1;
      for (const fid of fileIds) {
        totalProgress += (s.progress[fid] || 0);
      }
      const avg = Math.round(totalProgress / fileCount);
      this.progressText = avg + '%';

      if (s.status === 'completed' || s.status === 'failed') {
        this.showDone = true;
      }
    }
  }

  getTotalProgress(s: TransferSession): number {
    const ids = Object.keys(s.progress);
    if (ids.length === 0) {
      return 0;
    }
    let total = 0;
    for (const id of ids) {
      total += (s.progress[id] || 0);
    }
    return Math.round(total / ids.length);
  }

  goBack(): void {
    router.back();
  }

  build() {
    Column() {
      // ── Top bar ──
      Row() {
        Text('←')
          .fontSize(22)
          .fontColor('#007AFF')
          .onClick(() => {
            this.goBack();
          })

        Text(this.session?.direction === 'send' ? '发送文件' : '接收文件')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1a1a1a')
          .layoutWeight(1)
          .textAlign(TextAlign.Center)

        // Placeholder for symmetry
        Text('  ')
          .fontSize(22)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .backgroundColor('#ffffff')

      // ── Content ──
      if (this.session === null) {
        Column() {
          Text('会话未找到')
            .fontSize(15)
            .fontColor('#999999')
            .margin({ top: 40 })
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        Scroll() {
          Column() {
            // Status indicator
            Column() {
              if (this.session!.status === 'completed') {
                Text('✓')
                  .fontSize(48)
                  .fontColor('#34C759')
                Text('传输完成')
                  .fontSize(18)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#333333')
                  .margin({ top: 8 })
              } else if (this.session!.status === 'failed') {
                Text('✗')
                  .fontSize(48)
                  .fontColor('#FF3B30')
                Text('传输失败')
                  .fontSize(18)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#333333')
                  .margin({ top: 8 })
              } else {
                // Transferring animation — simple circular text
                Text(this.progressText)
                  .fontSize(48)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#007AFF')
                Text('传输中...')
                  .fontSize(16)
                  .fontColor('#888888')
                  .margin({ top: 4 })
              }
            }
            .width('100%')
            .padding({ top: 32, bottom: 24 })
            .alignItems(HorizontalAlign.Center)

            // ── Info card ──
            Column() {
              Row() {
                Text(this.session!.direction === 'send' ? '发送至' : '来自')
                  .fontSize(12)
                  .fontColor('#999999')
                Text('  ' + (this.session!.device.alias || 'Unknown'))
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#333333')
              }
              .width('100%')
              .margin({ bottom: 8 })

              Row() {
                Text('总大小')
                  .fontSize(12)
                  .fontColor('#999999')
                Text('  ' + formatFileSize(this.session!.totalBytes || this.getTotalBytes()))
                  .fontSize(14)
                  .fontColor('#333333')
              }
              .width('100%')
            }
            .width('100%')
            .padding(16)
            .backgroundColor('#ffffff')
            .borderRadius(12)
            .margin({ left: 16, right: 16 })

            // ── File list with individual progress ──
            Column() {
              Text('文件列表')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor('#666666')
                .width('100%')
                .padding({ left: 4, bottom: 10 })

              ForEach(Object.keys(this.session!.tokens), (fileId: string) => {
                Column() {
                  Row() {
                    Column() {
                      Text(this.session!.fileNames[fileId] || fileId)
                        .fontSize(14)
                        .fontColor('#333333')
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })

                      Text(formatFileSize(this.session!.fileSizes[fileId] || 0))
                        .fontSize(11)
                        .fontColor('#999999')
                        .margin({ top: 2 })
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)

                    Text(this.getFileProgressText(fileId))
                      .fontSize(14)
                      .fontColor(this.getFileProgressColor(fileId))
                  }
                  .width('100%')

                  // Progress bar
                  Progress({
                    value: this.session!.progress[fileId] || 0,
                    total: 100,
                    type: ProgressType.Linear
                  })
                    .width('100%')
                    .height(4)
                    .color(this.getFileProgressColor(fileId))
                    .margin({ top: 6 })
                }
                .width('100%')
                .padding(12)
                .backgroundColor('#ffffff')
                .borderRadius(8)
                .margin({ top: 4 })
              })
            }
            .width('100%')
            .padding(16)
            .backgroundColor('#ffffff')
            .borderRadius(12)
            .margin({ top: 12, left: 16, right: 16 })

            // ── Back button when done ──
            if (this.showDone) {
              Button('返回')
                .fontSize(15)
                .backgroundColor('#007AFF')
                .fontColor('#ffffff')
                .height(44)
                .borderRadius(22)
                .width('50%')
                .margin({ top: 32, bottom: 40 })
                .onClick(() => {
                  this.goBack();
                })
            }
          }
        }
        .scrollable(ScrollDirection.Vertical)
        .scrollBar(BarState.Off)
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#f5f5f5')
  }

  getTotalBytes(): number {
    if (!this.session) {
      return 0;
    }
    let total = 0;
    const ids = Object.keys(this.session.fileSizes);
    for (const id of ids) {
      total += (this.session.fileSizes[id] || 0);
    }
    return total;
  }

  getFileProgressText(fileId: string): string {
    const p = this.session!.progress[fileId];
    if (p === undefined || p < 0) {
      return '失败';
    }
    if (p >= 100) {
      return '✓';
    }
    return p + '%';
  }

  getFileProgressColor(fileId: string): string {
    const p = this.session!.progress[fileId];
    if (p === undefined || p < 0) {
      return '#FF3B30';
    }
    if (p >= 100) {
      return '#34C759';
    }
    return '#007AFF';
  }
}
