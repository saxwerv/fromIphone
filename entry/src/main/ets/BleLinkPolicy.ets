export interface BleLinkGuardState {
  starting: boolean;
  connecting: boolean;
  scanning: boolean;
  repairing: boolean;
  gattPresent: boolean;
  connected: boolean;
}

/**
 * A foreground start() call must not create a second scanner while an
 * earlier connect / discovery / repair is still in flight.
 */
export function canStartInitialScan(state: BleLinkGuardState): boolean {
  return !state.starting && !state.connecting && !state.scanning &&
    !state.repairing && !state.gattPresent && !state.connected;
}

export function nextHeartbeatSequence(current: number): number {
  const next: number = (current + 1) >>> 0;
  return next === 0 ? 1 : next;
}

/**
 * Ignore ACKs that belong to a previous connection. A small backwards
 * window keeps late ACKs for the previous heartbeat valid.
 */
export function isPlausibleHeartbeatAck(
  ackSeq: number,
  latestSeq: number,
  maxLag: number = 2
): boolean {
  if (!Number.isFinite(ackSeq) || !Number.isFinite(latestSeq)) return false;
  if (ackSeq <= 0 || latestSeq <= 0) return false;
  if (ackSeq > latestSeq) return false;
  return latestSeq - ackSeq <= maxLag;
}

export function firstAckTimedOut(
  now: number,
  firstSentAt: number,
  timeoutMs: number
): boolean {
  return firstSentAt > 0 && now - firstSentAt >= timeoutMs;
}

/**
 * Returns true only after the configured number of consecutive heartbeat
 * ticks have observed an expired ACK deadline.
 */
export function steadyAckTimedOut(
  now: number,
  lastAckAt: number,
  timeoutMs: number,
  missed: number,
  limit: number
): boolean {
  if (lastAckAt <= 0) return false;
  if (now - lastAckAt < timeoutMs) return false;
  return missed + 1 >= Math.max(1, limit);
}
