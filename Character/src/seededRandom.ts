export interface BehaviorRandom {
  reseed(seed: bigint): void;
  next(): number;
}

const MASK_64_BITS = (1n << 64n) - 1n;
const MASK_53_BITS = (1n << 53n) - 1n;
const UNIT_53 = 2 ** 53;
const ZERO_SEED_STATE = 0x9e37_79b9_7f4a_7c15n;

export class SeededBehaviorRandom implements BehaviorRandom {
  private state = ZERO_SEED_STATE;

  public constructor(seed = 0n) {
    this.reseed(seed);
  }

  public reseed(seed: bigint): void {
    const masked = seed & MASK_64_BITS;
    this.state = masked === 0n ? ZERO_SEED_STATE : masked;
  }

  public next(): number {
    let value = this.state;
    value ^= (value << 13n) & MASK_64_BITS;
    value ^= value >> 7n;
    value ^= (value << 17n) & MASK_64_BITS;
    value &= MASK_64_BITS;
    this.state = value === 0n ? ZERO_SEED_STATE : value;
    return Number(this.state & MASK_53_BITS) / UNIT_53;
  }
}
