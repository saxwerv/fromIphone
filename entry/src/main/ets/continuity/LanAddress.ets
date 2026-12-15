import { wifiManager } from '@kit.ConnectivityKit';
import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-LAN';
const HOTSPOT_GATEWAY: string = '192.168.43.1';

export interface LanAddressInfo {
  ip: string;
  interfaceName: string;
  isWifi: boolean;
  vpnActive: boolean;
}

interface LanScan {
  candidates: LanAddressInfo[];
  vpnActive: boolean;
}

function isVirtualInterface(name: string): boolean {
  const value: string = name.toLowerCase();
  return value.startsWith('tun') || value.startsWith('ppp') ||
    value.startsWith('utun') || value.indexOf('vpn') >= 0;
}

function isLanInterface(name: string): boolean {
  const value: string = name.toLowerCase();
  if (value.startsWith('rmnet') || value.indexOf('mobile') >= 0 ||
    value.indexOf('cellular') >= 0) {
    return false;
  }
  return value.startsWith('wlan') || value.startsWith('eth');
}

function ipv4Parts(ip: string): number[] {
  const parts: string[] = ip.trim().split('.');
  if (parts.length !== 4) return [];
  const parsed: number[] = [];
  for (const part of parts) {
    const value: number = Number(part);
    if (!Number.isFinite(value) || value < 0 || value > 255) return [];
    parsed.push(value);
  }
  return parsed;
}

function sameSubnet(localIP: string, peerIP: string): boolean {
  const local: number[] = ipv4Parts(localIP);
  const peer: number[] = ipv4Parts(peerIP);
  if (local.length !== 4 || peer.length !== 4) return false;
  if (local[0] !== peer[0] || local[1] !== peer[1]) return false;
  if (local[0] === 192 && local[1] === 168) {
    return local[2] === peer[2];
  }
  if (local[0] === 172 && local[1] >= 16 && local[1] <= 31) {
    return local[2] === peer[2];
  }
  if (local[0] === 10) {
    return local[2] === peer[2];
  }
  return local[2] === peer[2];
}

export function isSameSubnet(localIP: string, peerIP: string): boolean {
  return sameSubnet(localIP, peerIP);
}

/**
 * A mount address is usable only when it is on the iPhone's subnet.
 * CGNAT/Tailscale-style 100.64.0.0/10 addresses are excluded unless the
 * iPhone itself is on that same CGNAT network.
 */
export function isMountAddressForPeer(candidateIP: string, peerIP: string): boolean {
  const candidate: string = candidateIP.trim();
  const peer: string = peerIP.trim();
  if (candidate.length === 0) return false;
  if (peer.length === 0) return !isCgnatOrVirtual(candidate);
  if (isCgnatOrVirtual(candidate)) {
    return isCgnatOrVirtual(peer);
  }
  return sameSubnet(candidate, peer);
}

function rankCandidate(
  candidate: LanAddressInfo,
  peerIP: string,
  hotspotActive: boolean
): number {
  const name: string = candidate.interfaceName.toLowerCase();
  const peerMatches: boolean =
    peerIP.trim().length > 0 && sameSubnet(candidate.ip, peerIP);
  let rank: number = peerMatches ? 0 : 100;
  if (hotspotActive && name === 'wlan1') rank += 0;
  else if (name === 'wlan0') rank += 1;
  else if (name === 'wlan1') rank += 2;
  else if (name.startsWith('wlan')) rank += 4;
  else rank += 20;
  return rank;
}

/**
 * Select the Huawei receiver address for a known iPhone peer.
 *
 * With a known peer, only an address on the peer's subnet is returned; CGNAT
 * 100.64.0.0/10 is allowed only when the peer is also CGNAT. With no peer,
 * prefer hotspot wlan1, wlan0, another wlan, then eth. rmnet and other
 * cellular interfaces never enter the candidate list.
 */
export function chooseLocalIPFromCandidates(
  peerIP: string,
  candidates: LanAddressInfo[],
  hotspotActive: boolean
): string {
  const baseUsable: LanAddressInfo[] = candidates.filter(
    (candidate: LanAddressInfo): boolean =>
      candidate.ip.length > 0 && !candidate.ip.startsWith('127.') &&
      !candidate.ip.startsWith('169.254.') &&
      isLanInterface(candidate.interfaceName)
  );
  const peerKnown: boolean = peerIP.trim().length > 0;
  if (peerKnown) {
    const sameSubnetCandidates: LanAddressInfo[] = baseUsable.filter(
      (candidate: LanAddressInfo): boolean =>
        isMountAddressForPeer(candidate.ip, peerIP)
    );
    if (sameSubnetCandidates.length === 0) {
      if (hotspotActive && sameSubnet(HOTSPOT_GATEWAY, peerIP)) {
        return HOTSPOT_GATEWAY;
      }
      return '';
    }
    sameSubnetCandidates.sort(
      (left: LanAddressInfo, right: LanAddressInfo): number =>
        rankCandidate(left, peerIP, hotspotActive) -
        rankCandidate(right, peerIP, hotspotActive)
    );
    return sameSubnetCandidates[0].ip;
  }

  const usable: LanAddressInfo[] = baseUsable.filter(
    (candidate: LanAddressInfo): boolean =>
      !isCgnatOrVirtual(candidate.ip)
  );
  if (usable.length === 0) {
    return hotspotActive ? HOTSPOT_GATEWAY : '';
  }
  const wlan1: LanAddressInfo | undefined = usable.find(
    (candidate: LanAddressInfo): boolean =>
      candidate.interfaceName.toLowerCase() === 'wlan1'
  );
  if (hotspotActive) {
    return wlan1 !== undefined ? wlan1.ip : HOTSPOT_GATEWAY;
  }
  const wlan0: LanAddressInfo | undefined = usable.find(
    (candidate: LanAddressInfo): boolean =>
      candidate.interfaceName.toLowerCase() === 'wlan0'
  );
  if (wlan0 !== undefined) return wlan0.ip;
  if (wlan1 !== undefined) return wlan1.ip;
  const wifi: LanAddressInfo | undefined = usable.find(
    (candidate: LanAddressInfo): boolean => candidate.isWifi
  );
  return wifi !== undefined ? wifi.ip : usable[0].ip;
}

async function scanLanCandidates(): Promise<LanScan> {
  const candidates: LanAddressInfo[] = [];
  let vpnActive: boolean = false;
  try {
    const nets = await connection.getAllNets();
    for (const net of nets) {
      try {
        const props = await connection.getConnectionProperties(net);
        const name: string = (props.interfaceName ?? '').toLowerCase();
        const addresses: string = (props.linkAddresses ?? [])
          .map((link: connection.LinkAddress): string =>
            (link.address?.address ?? '').trim())
          .filter((address: string): boolean => address.length > 0)
          .join(',');
        hilog.info(DOMAIN, TAG,
          'net id=%{public}d if=%{public}s addrs=%{public}s',
          net.netId, name, addresses);
        if (isVirtualInterface(name)) vpnActive = true;
        if (!isLanInterface(name)) continue;
        for (const link of props.linkAddresses ?? []) {
          const address: string = (link.address?.address ?? '').trim();
          const family: number = link.address?.family ?? 0;
          if (address.length === 0 || (family !== 1 && address.indexOf(':') >= 0)) {
            continue;
          }
          if (address.startsWith('127.') ||
            address.startsWith('169.254.')) {
            continue;
          }
          candidates.push({
            ip: address,
            interfaceName: name,
            isWifi: name.startsWith('wlan'),
            vpnActive
          });
        }
      } catch {
        // One net can be unavailable; keep scanning the rest.
      }
    }
  } catch (error) {
    hilog.warn(DOMAIN, TAG, 'lan address lookup failed: %{public}s',
      (error as Error).message);
  }
  return { candidates, vpnActive };
}

export async function getLanCandidates(): Promise<LanAddressInfo[]> {
  return (await scanLanCandidates()).candidates;
}

export async function chooseLocalIP(peerIP: string = ''): Promise<string> {
  const scan: LanScan = await scanLanCandidates();
  let hotspotActive: boolean = false;
  try {
    hotspotActive = wifiManager.isHotspotActive();
  } catch {
    // Hotspot state is unavailable on some builds.
  }
  const selected: string = chooseLocalIPFromCandidates(
    peerIP,
    scan.candidates,
    hotspotActive
  );
  hilog.info(DOMAIN, TAG,
    'choose peer=%{public}s hotspot=%{public}s -> %{public}s',
    peerIP, `${hotspotActive}`, selected);
  return selected;
}

/**
 * Backward-compatible single-address lookup. New code should call
 * chooseLocalIP(peerIP) so hotspot and peer-subnet topology are honoured.
 */
export async function getLanAddress(peerIP: string = ''): Promise<LanAddressInfo> {
  const scan: LanScan = await scanLanCandidates();
  let hotspotActive: boolean = false;
  try {
    hotspotActive = wifiManager.isHotspotActive();
  } catch {
    // Keep the interface-derived result.
  }
  const ip: string = chooseLocalIPFromCandidates(
    peerIP,
    scan.candidates,
    hotspotActive
  );
  const selected: LanAddressInfo | undefined = scan.candidates.find(
    (candidate: LanAddressInfo): boolean => candidate.ip === ip
  );
  return {
    ip,
    interfaceName: selected !== undefined ? selected.interfaceName : '',
    isWifi: selected !== undefined ? selected.isWifi : ip.length > 0,
    vpnActive: scan.vpnActive
  };
}

export function isCgnatOrVirtual(ip: string): boolean {
  if (ip.startsWith('100.')) {
    const second: number = Number(ip.split('.')[1] ?? '0');
    return second >= 64 && second <= 127;
  }
  return false;
}
