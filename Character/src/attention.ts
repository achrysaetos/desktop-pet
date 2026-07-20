import type { NormalizedTarget } from "./protocol";

export type SemanticAttentionCategory = "neutral" | "user" | "panel" | "work";
export type AttentionCategory = SemanticAttentionCategory | "pointer";

export interface ResolvedAttention<
  Category extends AttentionCategory = AttentionCategory,
> {
  category: Category;
  target: NormalizedTarget;
}
