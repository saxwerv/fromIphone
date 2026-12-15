import { ble, constant } from '@kit.ConnectivityKit';

const SERVICE: string = '7F1B3400-C7DA-40FF-83DC-8D72E32F8870';
const CHAR: string = '7F1B3401-C7DA-40FF-83DC-8D72E32F8870';

/**
 * 华为端作为 BLE central 连接 iPhone 星河桥。
 *
 * 图库的数据面走 HTTP，这条 BLE 链路只做一件事：
 * 周期性写心跳把 iOS 进程从挂起状态唤醒，让随后的 HTTP 请求有机会被处理。
 */
export class XingheBleLink {
  private client: ble.GattClientDevice | null = null;
  private characteristic: ble.BLECharacteristic | null = null;
  private sequence: number = 0;
  private starting: boolean = false;
  private scanHandler: ((results: Array<ble.ScanResult>) => void) | null = null;
  private stateHandler: ((event: ble.BLEConnectionChangeState) => void) | null = null;
  private onState: ((connected: boolean, status: string) => void) | null = null;

  isConnected(): boolean {
    return this.client !== null && this.characteristic !== null;
  }

  /** 失败不抛异常：BLE 只是保活通道，连不上不影响 HTTP 浏览。 */
  async start(onState: (connected: boolean, status: string) => void): Promise<boolean> {
    if (this.client !== null || this.starting) return this.isConnected();
    this.starting = true;
    this.onState = onState;
    try {
      this.report(false, '正在查找 iPhone');
      const deviceId: string = await this.findPhone();
      await this.connect(deviceId);
      return true;
    } catch (e) {
      console.warn(`[XHBR] ble start failed: ${(e as Error).message}`);
      this.teardown();
      this.report(false, '蓝牙未连接');
      return false;
    } finally {
      this.starting = false;
    }
  }

  stop(): void {
    this.teardown();
  }

  /** 写一帧心跳，唤醒 iPhone 进程。未连接时直接返回 false。 */
  async heartbeat(): Promise<boolean> {
    return this.writeFrame(2);
  }

  /** 写一帧“邀请”，用于碰一碰拉起通知。 */
  async invite(): Promise<boolean> {
    return this.writeFrame(1);
  }

  private async writeFrame(kind: number): Promise<boolean> {
    const client = this.client;
    const characteristic = this.characteristic;
    if (client === null || characteristic === null) return false;
    this.sequence = (this.sequence + 1) >>> 0;
    if (this.sequence === 0) this.sequence = 1;
    const frame = new ArrayBuffer(5);
    const view = new DataView(frame);
    view.setUint8(0, kind);
    view.setUint32(1, this.sequence, true);
    const value: ble.BLECharacteristic = {
      serviceUuid: SERVICE,
      characteristicUuid: CHAR,
      characteristicValue: frame,
      descriptors: characteristic.descriptors,
      properties: characteristic.properties
    };
    try {
      await client.writeCharacteristicValue(value, ble.GattWriteType.WRITE_NO_RESPONSE);
      return true;
    } catch (e) {
      console.warn(`[XHBR] write kind=${kind} failed: ${(e as Error).message}`);
      return false;
    }
  }

  private findPhone(): Promise<string> {
    return new Promise<string>((resolve: (value: string) => void, reject: (reason: Error) => void) => {
      let settled = false;
      const cleanup = (): void => {
        if (this.scanHandler !== null) {
          try { ble.off('BLEDeviceFind', this.scanHandler); } catch (_) {}
          this.scanHandler = null;
        }
        try { ble.stopBLEScan(); } catch (_) {}
      };
      this.scanHandler = (results: Array<ble.ScanResult>): void => {
        if (settled) return;
        for (const result of results) {
          if (result.deviceId && result.deviceId.length > 0) {
            settled = true;
            cleanup();
            console.info(`[XHBR] ble phone found id=${result.deviceId} rssi=${result.rssi}`);
            resolve(result.deviceId);
            return;
          }
        }
      };
      ble.on('BLEDeviceFind', this.scanHandler);
      try {
        ble.startBLEScan([{ serviceUuid: SERVICE }], { dutyMode: ble.ScanDuty.SCAN_MODE_LOW_LATENCY });
      } catch (e) {
        cleanup();
        reject(new Error((e as Error).message));
        return;
      }
      setTimeout(() => {
        if (settled) return;
        settled = true;
        cleanup();
        reject(new Error('未发现 iPhone 星河桥'));
      }, 10000);
    });
  }

  private async connect(deviceId: string): Promise<void> {
    const client = ble.createGattClientDevice(deviceId);
    this.client = client;
    this.stateHandler = (event: ble.BLEConnectionChangeState): void => {
      if (this.client !== client) return;
      if (event.state === constant.ProfileConnectionState.STATE_CONNECTED) {
        this.discover(client);
      } else if (event.state === constant.ProfileConnectionState.STATE_DISCONNECTED) {
        this.characteristic = null;
        this.report(false, '蓝牙已断开');
      }
    };
    client.on('BLEConnectionStateChange', this.stateHandler);
    this.report(false, '正在连接 iPhone');
    client.connect();
    // 等连接 + 服务发现完成，最多 5 秒
    for (let i = 0; i < 25; i++) {
      if (this.characteristic !== null) return;
      await new Promise<void>((r: () => void) => setTimeout(r, 200));
    }
  }

  private async discover(client: ble.GattClientDevice): Promise<void> {
    try {
      const services: Array<ble.GattService> = await client.getServices();
      let found: ble.BLECharacteristic | null = null;
      for (const service of services) {
        if (service.serviceUuid.toUpperCase() !== SERVICE) continue;
        for (const item of service.characteristics) {
          if (item.characteristicUuid.toUpperCase() === CHAR) found = item;
        }
      }
      if (found === null) {
        this.report(false, '未找到特征值');
        return;
      }
      this.characteristic = found;
      try {
        await client.setCharacteristicChangeNotification(found, true);
      } catch (_) {}
      console.info('[XHBR] ble ready for heartbeat');
      this.report(true, '蓝牙已连接');
    } catch (e) {
      console.warn(`[XHBR] discover failed: ${(e as Error).message}`);
      this.report(false, '服务发现失败');
    }
  }

  private teardown(): void {
    const client = this.client;
    this.client = null;
    this.characteristic = null;
    if (this.scanHandler !== null) {
      try { ble.off('BLEDeviceFind', this.scanHandler); } catch (_) {}
      this.scanHandler = null;
    }
    if (this.stateHandler !== null) {
      if (client !== null) {
        try { client.off('BLEConnectionStateChange', this.stateHandler); } catch (_) {}
      }
      this.stateHandler = null;
    }
    try { ble.stopBLEScan(); } catch (_) {}
    if (client !== null) {
      try { client.close(); } catch (_) {}
    }
    console.info('[XHBR] ble teardown');
  }

  private report(connected: boolean, status: string): void {
    const cb = this.onState;
    if (cb !== null) cb(connected, status);
  }
}
