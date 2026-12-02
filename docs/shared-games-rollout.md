# Shared Teen Patti and Lucky 7

## Plan

1. Build one GD-hosted authority with separate accounts and rounds for each game. Keep existing Laravel game endpoints and local wallet records.
2. Make each app reserve coins locally before submission. Recover the authoritative acceptance decision and settle the local wallet transaction exactly once.
3. Serve read-only shared snapshots through each app's original API and Redis. Prevent stale Node snapshots and keep the existing Flutter event contract.
4. Add GD Admin controls and rehearse both games with independent app databases. Cut over Teen Patti on both apps together, then Lucky 7.

Today both Laravel backends advance their own rounds and use their own local treasury and commission. In shared mode the host uses app-qualified bet references and normalizes each local stake before assessing commission and exposure. Both apps receive the same result and retain local wallet transactions.

Ratios are engine units per local coin. Defaults are 1.0000 for GD Live and 0.1000 for Talkieo. Rates have up to four decimal places. The ledger uses millionths of an engine unit so 5% commission is exact for every supported stake. Changes apply to the next round. The host snapshots game timing, odds, strategy and rates for each round.

## Production cutover

- Run migrations with both games in legacy mode. Provision the host and local workers, and a private HTTPS path from Talkieo to GD Live. Provision a random Talkieo service token on both VPSs. Keep the engine API private.
- Validate with the currently installed builds. Test delayed acceptance replies, retries across rollover, missed payout events and an unavailable host. Confirm the live game settings and approve opening treasury and commission balances before starting the host round worker for that game.
- Pause betting on both VPSs and finish or refund legacy rounds. Enable shared mode for the same game on both VPSs before resuming betting. Keep the other game in legacy mode.
- If there is a failure after shared bets are accepted, pause shared betting, recover outstanding reservations and settlements, and reconcile both databases against the host. Do not revert to legacy writers while shared bets remain outstanding.

The installed clients omit the displayed round key. The backend binds a new request at arrival. A brief rollover guard reduces stale-screen bets, but an old screen alone cannot prove the player's intended round. A new tap produces a new request ID.

### Three-server deployment

| Server | Deploy and configure |
|---|---|
| **1 · GD Live Laravel, Node, Redis and DB** | Deploy GD Live Laravel and Node from `/var/www/gd_live_final`. The Node unit is `gd-live-server.service`. Run both shared-game migrations on the existing GD database. Set `SHARED_GAMES_HOST=true` and the service token in Laravel. Install the GD worker template. Keep GD Node on the existing GD Laravel API and GD Redis. |
| **2 · Talkieo Laravel, DB and Redis** | Deploy Talkieo Laravel from `/var/www/liveapp/current/liveapp laravel` and run both local shared-game migrations on its existing database. Set the same service token and `SHARED_GAMES_URL` to Server 1’s private HTTPS base URL without `/api`. Install the Talkieo worker template. Keep Laravel and the new workers on the existing Talkieo Redis instance on this server. |
| **3 · Talkieo Node** | Deploy Talkieo Node from `/var/www/liveapp/current/live-presence-ws nodejs`, including `shared-game-snapshots.js`, and restart `liveapp-ws.service`. Keep `API_BASE` pointed to Server 2’s Laravel API (including `/api`), `REDIS_URL` pointed to Server 2 at `187.127.162.27:6379`, and `WS_INTERNAL_KEY` matched to Server 2. |

- Preserve the production checkouts. All three verified deployment baselines are in the history of the GitHub release. Use fast-forward-only deployment and preserve the server-local configuration and tracked edits. Before changing a checkout, confirm that the current revision is still an ancestor of the approved release.
- Keep `SHARED_GAMES_TEEN_PATTI=false` and `SHARED_GAMES_LUCKY_7=false` on Servers 1 and 2 during the first deploy. The matching flags switch on one game at a time on those two servers. Both Node processes use their existing Laravel snapshot endpoints.
- Restrict Server 1’s `/api/internal/shared-games/` in Apache to Server 2’s verified source address. When using the public HTTPS route, use Server 2’s verified public egress IP. Use a random service token of at least 32 characters on the two Laravel hosts. Keep TLS verification enabled and synchronize server clocks. Server 3 continues its existing connections to Talkieo Laravel and Redis.
- For each cutover, deploy both Node patches before enabling the game. Confirm Talkieo Laravel publishes to the same Redis instance Talkieo Node subscribes to. Keep the database and Redis ports private.
- Use the [worker templates](../gd_live_backend/scripts/systemd/) after confirming the worker user, PHP binary and working directory. Install the matching template on Servers 1 and 2. The GD worker uses `/var/www/gd_live_final/gd_live_backend` on Server 1. At cutover, refresh Laravel config and restart the affected PHP and Node services. Start `gd-shared-game@teen_patti` and `talkieo-shared-game@teen_patti` first. Use `seven_up_down` for Lucky 7. Restart the active workers on subsequent deploys so they pick up new code and config.
- Keep the host paused in GD Admin during staging. Pause player-facing betting on both VPSs and drain legacy rounds. Load approved opening balances or explicitly choose zero. GD Admin requires a recent sync from both workers and opening balances recorded for the game before it can resume.
- A stale or unavailable host leaves new betting closed on the app whose snapshots went stale. The worker resumes outstanding submissions and original wallet settlement when connectivity returns. For rollback after accepted bets, pause via GD Admin, let the workers finish, and reconcile upstream receipts against both app wallets before deciding on a migration back.
- Shared treasury stays nonnegative. If the configured winning strategy selects a result the treasury cannot cover, the host cancels that round and reverses the stakes and commission. Verify the live winner strategy and payout multipliers before activation. Synthetic display bets are disabled for shared rounds.

## Local validation and release gates

- Run the GD Live shared and legacy game suites and the Talkieo game and feature-gate suites with disposable databases.
- Check both Node files with `node --check` and run `node --test gd_live_server/tests/shared-game-snapshots.test.js`.
- Test with the shipped apps in staging. Verify a stale-screen bet near rollover, a retry with the same request ID, a dropped acceptance response, loss of Redis and a reconnect during Lucky 7 payout. Check both wallet history and the GD Admin reconciliation view before enabling the next game.

### Recovery and edge cases

- After recording opening balances, GD Admin → Shared games → Adjust treasury can add or withdraw shared units for each game. Every adjustment requires a reason and records the acting admin in the ledger. Withdrawals must leave enough treasury to cover any outcome of an in-progress round.
- Run both shared-game migrations on each app VPS before restarting workers. Once an app has mirrored a shared round, the shared-mode latch keeps legacy writers disabled even if a flag is removed. A switch back to independent rounds requires a reconciled migration.
- Shared admin refunds use the existing local bet action. The host serializes the refund with settlement and reverses the original allocation once. Accepted bets can be refunded before settlement starts. Losing bets can be refunded after settlement when the treasury can cover the reversal. Paid winning bets retain their payout. Requests with a lost reply remain queued locally.
- A pending acceptance blocks a new tap for that player and game until the original request resolves. Rejected reservations restore wallet coins without adding lifetime spend. Recovered acceptances reuse the original debit. Game debits retain the apps’ existing exclusion from lifetime spend.
- Local wallet revisions let Lucky 7 refresh its private wallet after Redis misses a notification or its socket reconnects. A regressed engine version fails closed. The bulk user purge and auto-increment reset are blocked after shared bets exist because both databases use those bet references for reconciliation.
