/**
 * Canonical ERC-8004 feedback payload + hash.
 *
 * This is the single source of truth for both:
 *   - the on-chain `feedbackHash` (passed to ReputationRegistry.giveFeedback), and
 *   - the off-chain JSON served at the public `verify` endpoint.
 *
 * Field order is FIXED. JSON.stringify (with no replacer) preserves insertion
 * order in V8, so the typed-literal order below IS the canonical byte order.
 * Two parties hashing the same prediction therefore produce identical bytes and
 * thus identical keccak256.
 *
 * NOTE FOR VERIFIERS: always hash the EXACT bytes served by the `verify`
 * endpoint (`payloadJson`) — never a re-stringified parse of the object. These
 * builders document HOW those bytes are produced; the authoritative bytes are
 * the ones served on the wire (see verify.ts).
 */
import { keccak256, stringToHex, type Hex } from "viem";

export interface FeedbackPayload {
  agentRegistry: string;
  agentId: number;
  clientAddress: string;
  predictionId: number;
  createdAt: string;
  resolvedAt: string;
  value: 0 | 1;
  valueDecimals: 0;
  tag1: "predictionResult";
  tag2: string;
  endpoint: string;
  prediction: {
    claim: string;
    predictedValue: number | null;
    confidence: number | null;
    resolvesAt: string;
    sourceUrl: string | null;
    outcome: string;
    grade: number | null;
  };
  solana: { memoTx: string; anchoredAt: string | null } | null;
}

export interface AnchorContext {
  reputationRegistry: string;
  identityRegistry: string;
  chainId: number;
  graderAddress: string;
  agentId: bigint;
  publicBaseUrl: string;
}

/** A resolved, graded prediction (source-agnostic). */
export interface ResolvedPrediction {
  id: number;
  agentSlug: string;
  marketKind: string;
  marketId: string;
  claim: string;
  predictedValue: string | number | null;
  confidence: string | number | null;
  resolvesAt: Date | string;
  sourceUrl: string | null;
  createdAt: Date | string;
  outcome: "WIN" | "LOSS";
  grade: string | number | null;
  /** Optional Solana memo cross-anchor. */
  anchorSig?: string | null;
  anchoredAt?: Date | string | null;
}

/**
 * Optional sport/slug-specific override for the `tag2` prefix. In production a
 * few agent variants map their slug to a sport-specific prefix; everything else
 * falls back to the prediction's `marketKind`. Pass the same map the producer
 * used to reproduce byte-identical `tag2`.
 */
export type Tag2PrefixMap = Record<string, string>;

function iso(d: Date | string): string {
  return new Date(d).toISOString();
}

function num(v: string | number | null): number | null {
  return v === null ? null : Number(v);
}

export function buildFeedbackPayload(
  p: ResolvedPrediction,
  c: AnchorContext,
  resolvedAt?: Date,
  tag2Prefix: Tag2PrefixMap = {},
): FeedbackPayload {
  const value: 0 | 1 = p.outcome === "WIN" ? 1 : 0;
  return {
    // ERC-8004: agentRegistry identifies WHERE the agent's identity NFT lives
    // (the IdentityRegistry), not the ReputationRegistry that holds feedback.
    agentRegistry: `eip155:${c.chainId}:${c.identityRegistry.toLowerCase()}`,
    agentId: Number(c.agentId),
    clientAddress: `eip155:${c.chainId}:${c.graderAddress.toLowerCase()}`,
    predictionId: p.id,
    createdAt: iso(p.createdAt),
    // Caller pins resolvedAt to the exact instant used at anchor time so that on
    // /verify we can reproduce byte-identical JSON -> identical hash.
    resolvedAt: iso(resolvedAt ?? new Date()),
    value,
    valueDecimals: 0,
    tag1: "predictionResult",
    tag2: `${tag2Prefix[p.agentSlug] ?? p.marketKind}:${p.marketId}`,
    endpoint: `${c.publicBaseUrl}/api/arena/verify/${p.id}`,
    prediction: {
      claim: p.claim,
      predictedValue: num(p.predictedValue),
      confidence: num(p.confidence),
      resolvesAt: iso(p.resolvesAt),
      sourceUrl: p.sourceUrl,
      outcome: p.outcome,
      grade: num(p.grade),
    },
    solana: p.anchorSig
      ? { memoTx: p.anchorSig, anchoredAt: p.anchoredAt ? iso(p.anchoredAt) : null }
      : null,
  };
}

/**
 * Sport-specific row for NBA ATS picks. Flattened into the same FeedbackPayload
 * shape so /verify/:id and /verify/edge/:id are byte-equivalent primitives.
 */
export interface EdgePredictionRow {
  id: number;
  gameId: string | null;
  homeTeam: string | null;
  awayTeam: string | null;
  lineSpread: number | null;
  modelSpread: number | null;
  edge: number | null;
  edgeSide: string | null;
  confidence: number | null;
  modelCorrect: boolean | null;
  coveredSpread: boolean | null;
  createdAt: Date | string;
  gradedAt: Date | string | null;
}

export function buildEdgeFeedbackPayload(
  p: EdgePredictionRow,
  c: AnchorContext,
  resolvedAt?: Date,
): FeedbackPayload {
  const value: 0 | 1 = p.modelCorrect === true ? 1 : 0;
  const outcome = p.modelCorrect === true ? "WIN" : "LOSS";
  const side = p.edgeSide ?? "?";
  const teams = `${p.awayTeam ?? "AWAY"} @ ${p.homeTeam ?? "HOME"}`;
  const claim = `[NBA ATS] ${teams} — model favors ${side} at line ${p.lineSpread ?? "?"} (model ${p.modelSpread ?? "?"}, edge ${p.edge ?? "?"})`;
  const resolvesAt = p.gradedAt ?? p.createdAt;

  return {
    agentRegistry: `eip155:${c.chainId}:${c.identityRegistry.toLowerCase()}`,
    agentId: Number(c.agentId),
    clientAddress: `eip155:${c.chainId}:${c.graderAddress.toLowerCase()}`,
    predictionId: p.id,
    createdAt: iso(p.createdAt),
    resolvedAt: iso(resolvedAt ?? new Date()),
    value,
    valueDecimals: 0,
    tag1: "predictionResult",
    tag2: `nba-ats:${p.gameId ?? "unknown"}`,
    endpoint: `${c.publicBaseUrl}/api/arena/verify/edge/${p.id}`,
    prediction: {
      claim,
      predictedValue: p.modelSpread,
      confidence: p.confidence,
      resolvesAt: iso(resolvesAt),
      sourceUrl: null,
      outcome,
      grade: p.coveredSpread === null ? null : p.coveredSpread ? 1 : 0,
    },
    solana: null,
  };
}

/** keccak256 over the canonical UTF-8 JSON bytes. */
export function feedbackHashOf(payload: FeedbackPayload): Hex {
  const json = JSON.stringify(payload);
  return keccak256(stringToHex(json));
}

/** Hash an exact, already-serialized canonical byte-string (preferred for verification). */
export function feedbackHashOfJson(payloadJson: string): Hex {
  return keccak256(stringToHex(payloadJson));
}
