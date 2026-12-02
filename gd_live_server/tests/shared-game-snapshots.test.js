'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');
const { createSnapshotTracker, safeSnapshot } = require('../shared-game-snapshots');

test('an overlapping poll cannot replace a newer round', () => {
  const tracker = createSnapshotTracker();
  const poll = tracker.begin();
  const event = tracker.begin();

  assert.equal(tracker.accept({ shared_snapshot_version: 8 }, event), true);
  assert.equal(tracker.accept({ shared_snapshot_version: 7 }, poll), false);
  assert.equal(tracker.accept({ shared_snapshot_version: 8 }, poll), false);
  assert.equal(tracker.accept({ round: {} }, tracker.begin()), false);
  assert.equal(tracker.accept({ shared_snapshot_version: 9 }, tracker.begin()), true);
});

test('a cached shared round stops advertising betting at its clock or freshness limit', () => {
  const payload = {
    shared_snapshot_version: 8,
    shared_snapshot_valid_until: 4,
    round: { phase: 'betting', locks_at: '1970-01-01T00:00:05Z', countdown_seconds: 5 },
  };

  assert.equal(safeSnapshot(payload, 3000), payload);
  assert.equal(safeSnapshot(payload, 4000).round.phase, 'locked');
  assert.equal(safeSnapshot({ ...payload, shared_snapshot_valid_until: 6 }, 5000).round.countdown_seconds, 0);
  assert.equal(payload.round.phase, 'betting');
});

test('disabling a game invalidates fetches that already started', () => {
  const tracker = createSnapshotTracker();
  const old = tracker.begin();
  tracker.reset();
  assert.equal(tracker.accept({ shared_snapshot_version: 8 }, old), false);
  assert.equal(tracker.accept({ shared_snapshot_version: 8 }, tracker.begin()), true);
});

test('a wallet revision refreshes connected and rejoining Lucky 7 players', () => {
  const { walletRefreshEvent } = require('../shared-game-snapshots');
  const snapshot = { shared_snapshot_version: 8, shared_wallet_revision: 2, shared_wallet_round: 'round-two' };
  assert.deepEqual(walletRefreshEvent(snapshot, { shared_wallet_revision: 1 }), { round_key: 'round-two' });
  assert.deepEqual(walletRefreshEvent(snapshot), { round_key: 'round-two' });
  assert.equal(walletRefreshEvent(snapshot, snapshot), null);
  assert.equal(walletRefreshEvent({ shared_wallet_revision: 1 }), null);
});
