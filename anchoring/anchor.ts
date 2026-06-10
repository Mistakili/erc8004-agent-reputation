/**
 * Reference: how the grader anchors one graded outcome as ERC-8004 feedback.
 *
 * This shows the write path the autonomous agent runs after a prediction is
 * graded. It is intentionally self-contained (no database / scheduler) so the
 * mechanism is easy to audit. In production this runs on a timer over the set
 * of resolved-but-unanchored predictions.
 *
 * Required env:
 *   GRADER_PRIVATE_KEY        0x… key of the feedback client (NOT the agent owner)
 *   REPUTATION_REGISTRY       deployed ReputationRegistry address
 *   IDENTITY_REGISTRY         deployed IdentityRegistry address
 *   RPC_URL                   chain RPC (default https://rpc.mantle.xyz)
 *   CHAIN_ID                  e.g. 5000 (Mantle mainnet)
 *   AGENT_ID                  e.g. 1
 *   PUBLIC_BASE_URL           host serving /api/arena/verify/:id
 */
import {
  createPublicClient,
  createWalletClient,
  http,
  parseAbi,
  type Hex,
  type Address,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import {
  buildFeedbackPayload,
  feedbackHashOf,
  type ResolvedPrediction,
  type AnchorContext,
} from "./feedback-payload.js";

const REPUTATION_ABI = parseAbi([
  "function giveFeedback(uint256 agentId, int128 value, uint8 valueDecimals, string tag1, string tag2, string endpoint, string feedbackURI, bytes32 feedbackHash)",
]);

export async function anchorOne(p: ResolvedPrediction): Promise<Hex> {
  const graderKey = required("GRADER_PRIVATE_KEY") as Hex;
  const account = privateKeyToAccount(graderKey);

  const ctx: AnchorContext = {
    reputationRegistry: required("REPUTATION_REGISTRY"),
    identityRegistry: required("IDENTITY_REGISTRY"),
    chainId: Number(process.env.CHAIN_ID ?? "5000"),
    graderAddress: account.address,
    agentId: BigInt(process.env.AGENT_ID ?? "1"),
    publicBaseUrl: (process.env.PUBLIC_BASE_URL ?? "https://soliris.pro").replace(/\/+$/, ""),
  };

  const rpcUrl = process.env.RPC_URL ?? "https://rpc.mantle.xyz";
  const publicClient = createPublicClient({ transport: http(rpcUrl) });
  const walletClient = createWalletClient({ account, transport: http(rpcUrl) });

  // Pin resolvedAt so the served /verify JSON reproduces byte-identical bytes.
  const resolvedAt = new Date();
  const payload = buildFeedbackPayload(p, ctx, resolvedAt);
  const feedbackHash = feedbackHashOf(payload);
  const value = payload.value; // 1 = WIN, 0 = LOSS

  const { request } = await publicClient.simulateContract({
    account,
    address: ctx.reputationRegistry as Address,
    abi: REPUTATION_ABI,
    functionName: "giveFeedback",
    args: [
      ctx.agentId,
      BigInt(value),
      0, // valueDecimals
      payload.tag1,
      payload.tag2,
      payload.endpoint,
      payload.endpoint, // feedbackURI (canonical JSON is served at endpoint)
      feedbackHash,
    ],
  });

  const txHash = await walletClient.writeContract(request);
  await publicClient.waitForTransactionReceipt({ hash: txHash });
  return txHash;
}

function required(name: string): string {
  const v = (process.env[name] ?? "").trim();
  if (!v) throw new Error(`missing required env: ${name}`);
  return v;
}
