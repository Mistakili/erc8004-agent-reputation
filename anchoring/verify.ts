/**
 * End-to-end verifier for an ERC-8004 reputation attestation.
 *
 * Usage:
 *   npx tsx verify.ts <verifyEndpointUrl> <txHash> [rpcUrl]
 *
 * Example:
 *   npx tsx verify.ts \
 *     https://soliris.pro/api/arena/verify/edge/201 \
 *     0xc063a2f217ca1d623f3ac18930f60db75b8ad74c45c5b53a184edb8093bc193d
 *
 * Checks performed:
 *   1. Off-chain integrity: keccak256(utf8(payloadJson)) === claimed hash.
 *   2. On-chain binding:   the NewFeedback event in the given tx carries the
 *      SAME feedbackHash (the hash is emitted in the event, not stored in a
 *      view-call struct).
 */
import {
  createPublicClient,
  http,
  keccak256,
  stringToHex,
  parseAbiItem,
  parseEventLogs,
  type Hex,
} from "viem";

const NEW_FEEDBACK = parseAbiItem(
  "event NewFeedback(uint256 indexed agentId, address indexed clientAddress, uint64 feedbackIndex, int128 value, uint8 valueDecimals, string indexed indexedTag1, string tag1, string tag2, string endpoint, string feedbackURI, bytes32 feedbackHash)",
);

const DEFAULT_RPC = "https://rpc.mantle.xyz";

async function main() {
  const [verifyUrl, txHash, rpcUrlArg] = process.argv.slice(2);
  if (!verifyUrl || !txHash) {
    console.error("Usage: tsx verify.ts <verifyEndpointUrl> <txHash> [rpcUrl]");
    process.exit(2);
  }
  const rpcUrl = rpcUrlArg || DEFAULT_RPC;

  // ── 1. Fetch the canonical payload + claimed hash from the verify endpoint ──
  const res = await fetch(verifyUrl);
  if (!res.ok) {
    console.error(`verify endpoint returned HTTP ${res.status}`);
    process.exit(1);
  }
  const body: any = await res.json();
  const payloadJson: string | undefined = body.payloadJson;
  const claimedHash: string | undefined = body.hash;
  if (!payloadJson || !claimedHash) {
    console.error("verify endpoint response missing payloadJson or hash");
    process.exit(1);
  }

  // ── 2. Off-chain integrity ────────────────────────────────────────────────
  const recomputed = keccak256(stringToHex(payloadJson));
  const offChainOk = recomputed.toLowerCase() === claimedHash.toLowerCase();
  console.log("[1/2] off-chain integrity");
  console.log("      recomputed keccak256 :", recomputed);
  console.log("      claimed hash         :", claimedHash);
  console.log("      match                :", offChainOk ? "PASS" : "FAIL");
  if (!offChainOk) process.exit(1);

  // ── 3. On-chain binding (read the NewFeedback event from the tx) ───────────
  const client = createPublicClient({ transport: http(rpcUrl) });
  const receipt = await client.getTransactionReceipt({ hash: txHash as Hex });
  if (receipt.status !== "success") {
    console.error("transaction did not succeed on chain");
    process.exit(1);
  }

  let onChainHash: string | null = null;

  // Decode NewFeedback logs from this receipt.
  const events = parseEventLogs({ abi: [NEW_FEEDBACK], logs: receipt.logs });
  for (const ev of events) {
    if (ev.eventName === "NewFeedback") {
      onChainHash = (ev.args as any).feedbackHash as string;
      break;
    }
  }

  console.log("[2/2] on-chain binding");
  if (!onChainHash) {
    console.error("      no NewFeedback event found in tx — FAIL");
    process.exit(1);
  }
  const onChainOk = onChainHash.toLowerCase() === claimedHash.toLowerCase();
  console.log("      event feedbackHash   :", onChainHash);
  console.log("      claimed hash         :", claimedHash);
  console.log("      match                :", onChainOk ? "PASS" : "FAIL");
  if (!onChainOk) process.exit(1);

  console.log("\n✅ VERIFIED: off-chain payload and on-chain attestation agree.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
