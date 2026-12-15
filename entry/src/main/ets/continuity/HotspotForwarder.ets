import { socket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-HOTSPOT-FWD';
const LOOPBACK: string = '127.0.0.1';
const HOTSPOT_GATEWAY: string = '192.168.43.1';

interface ForwardTarget {
  host: string;
  port: number;
}

class ForwardPair {
  client: socket.TCPSocketConnection;
  upstream: socket.TCPSocket;
  clientClosed: boolean = false;
  upstreamClosed: boolean = false;
  ready: boolean = false;
  pending: ArrayBuffer[] = [];

  constructor(client: socket.TCPSocketConnection, upstream: socket.TCPSocket) {
    this.client = client;
    this.upstream = upstream;
  }
}

/**
 * HarmonyOS does not expose the tethering interface through getAllNets(),
 * and http.HttpRequest always uses the default (cellular) network. This
 * loopback TCP forwarder gives the app a local endpoint whose outbound socket
 * can be bound to the hotspot gateway, so requests actually leave via wlan1.
 */
export class HotspotForwarder {
  private static instance: HotspotForwarder = new HotspotForwarder();
  private servers: Map<number, socket.TCPSocketServer> = new Map();
  private targets: Map<number, ForwardTarget> = new Map();
  private pairs: Set<ForwardPair> = new Set();

  static get shared(): HotspotForwarder {
    return HotspotForwarder.instance;
  }

  async ensure(localPort: number, host: string, port: number): Promise<boolean> {
    const current: ForwardTarget | undefined = this.targets.get(localPort);
    if (current !== undefined && current.host === host &&
      current.port === port && this.servers.has(localPort)) {
      return true;
    }
    await this.stop(localPort);
    const server: socket.TCPSocketServer =
      socket.constructTCPSocketServerInstance();
    server.on('connect', (conn: socket.TCPSocketConnection): void => {
      this.accept(localPort, conn);
    });
    server.on('error', (error: Error): void => {
      hilog.warn(DOMAIN, TAG, 'forward server error: %{public}s',
        error.message);
    });
    try {
      await server.listen({
        address: LOOPBACK,
        port: localPort,
        family: 1
      });
      this.servers.set(localPort, server);
      this.targets.set(localPort, { host, port });
      hilog.info(DOMAIN, TAG,
        'forward ready local=%{public}d target=%{public}s:%{public}d',
        localPort, host, port);
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'forward listen failed: %{public}s',
        (error as Error).message);
      return false;
    }
  }

  private accept(localPort: number,
    client: socket.TCPSocketConnection): void {
    const target: ForwardTarget | undefined = this.targets.get(localPort);
    if (target === undefined) {
      client.close().catch((): void => {
        // Already gone.
      });
      return;
    }
    const upstream: socket.TCPSocket = socket.constructTCPSocketInstance();
    const pair: ForwardPair = new ForwardPair(client, upstream);
    this.pairs.add(pair);

    client.on('message', (info: socket.SocketMessageInfo): void => {
      if (pair.ready) {
        upstream.send({ data: info.message }).catch((error: Error): void => {
          hilog.warn(DOMAIN, TAG, 'upstream send failed: %{public}s',
            error.message);
          this.closePair(pair);
        });
      } else {
        pair.pending.push(info.message);
      }
    });
    client.on('close', (): void => {
      this.closePair(pair);
    });
    client.on('error', (): void => {
      this.closePair(pair);
    });
    upstream.on('message', (info: socket.SocketMessageInfo): void => {
      client.send({ data: info.message }).catch((error: Error): void => {
        hilog.warn(DOMAIN, TAG, 'client send failed: %{public}s',
          error.message);
        this.closePair(pair);
      });
    });
    upstream.on('close', (): void => {
      this.closePair(pair);
    });
    upstream.on('error', (): void => {
      this.closePair(pair);
    });
    this.connectUpstream(pair, target).catch((error: Error): void => {
      hilog.warn(DOMAIN, TAG, 'forward connect failed: %{public}s',
        error.message);
      this.closePair(pair);
    });
  }

  private async connectUpstream(pair: ForwardPair,
    target: ForwardTarget): Promise<void> {
    // Only bind when the target is on the standard Huawei hotspot subnet.
    // Other LANs (normal Wi-Fi) use the default route.
    if (target.host.startsWith('192.168.43.')) {
      try {
        await pair.upstream.bind({
          address: HOTSPOT_GATEWAY,
          port: 0,
          family: 1
        });
        hilog.info(DOMAIN, TAG, 'hotspot bind ok local=%{public}s',
          HOTSPOT_GATEWAY);
      } catch (error) {
        hilog.warn(DOMAIN, TAG,
          'hotspot bind failed, fallback to default route: %{public}s',
          (error as Error).message);
      }
    }
    await new Promise<void>((resolve: () => void,
      reject: (error: Error) => void): void => {
      let settled: boolean = false;
      const timer: number = setTimeout((): void => {
        if (settled) return;
        settled = true;
        reject(new Error('connect timeout'));
      }, 7000);
      pair.upstream.on('connect', (): void => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve();
      });
      pair.upstream.connect({
        address: {
          address: target.host,
          port: target.port,
          family: 1
        },
        timeout: 5000
      }, (error: Error): void => {
        if (error === undefined || error === null) return;
        // EINPROGRESS is reported while the non-blocking connect is still
        // running; the 'connect' event above is the authoritative success.
        if (`${error.message}`.indexOf('Operation in progress') >= 0) return;
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        reject(error);
      });
    });
    pair.ready = true;
    for (const chunk of pair.pending) {
      await pair.upstream.send({ data: chunk });
    }
    pair.pending = [];
    hilog.info(DOMAIN, TAG, 'forward connected to %{public}s:%{public}d',
      target.host, target.port);
  }

  private async closePair(pair: ForwardPair): Promise<void> {
    if (!pair.clientClosed) {
      pair.clientClosed = true;
      try {
        await pair.client.close();
      } catch {
        // Connection may already be gone.
      }
    }
    if (!pair.upstreamClosed) {
      pair.upstreamClosed = true;
      try {
        await pair.upstream.close();
      } catch {
        // Connection may already be gone.
      }
    }
    this.pairs.delete(pair);
  }

  async stop(localPort: number): Promise<void> {
    for (const pair of Array.from(this.pairs)) {
      await this.closePair(pair);
    }
    const server: socket.TCPSocketServer | undefined =
      this.servers.get(localPort);
    this.servers.delete(localPort);
    this.targets.delete(localPort);
    if (server !== undefined) {
      try {
        await server.close();
      } catch {
        // Already closed.
      }
    }
  }
}
