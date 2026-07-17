export interface BootstrapFailure {
  code: "bootstrap_failed" | "runtime_mismatch";
  message: string;
  recoverable: boolean;
}

export class RuntimeRootMismatchError extends Error {
  public constructor(message: string) {
    super(message);
    this.name = "RuntimeRootMismatchError";
  }
}

export function classifyBootstrapFailure(error: unknown): BootstrapFailure {
  if (error instanceof RuntimeRootMismatchError) {
    return {
      code: "runtime_mismatch",
      message: error.message,
      recoverable: false,
    };
  }
  return {
    code: "bootstrap_failed",
    message:
      error instanceof Error
        ? error.message
        : "Renderer initialization failed",
    recoverable: true,
  };
}
