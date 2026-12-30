import { execFileSync } from "node:child_process";

/** What the specs that reach into the cluster share. */
export function kubectl(namespace: string, ...args: string[]): string {
  return execFileSync("kubectl", ["-n", namespace, ...args], { encoding: "utf8" });
}

const primaryPod = (namespace: string) =>
  kubectl(
    namespace,
    ...["get", "pod", "-l", "cnpg.io/cluster=beekeepingit-postgres,cnpg.io/instanceRole=primary"],
    ...["-o", "jsonpath={.items[0].metadata.name}"],
  );

/** Runs a command in the primary database pod. */
export function inPrimary(namespace: string, ...command: string[]): string {
  return execFileSync(
    "kubectl",
    ["-n", namespace, "exec", primaryPod(namespace), "-c", "postgres", "--", ...command],
    {
      encoding: "utf8",
      // A dump of PowerSync's storage.
      maxBuffer: 256 * 1024 * 1024,
    },
  );
}

export const psql = (namespace: string, database: string, statement: string) =>
  inPrimary(
    namespace,
    ...["psql", "-U", "postgres", "-d", database, "-tAX", "-v", "ON_ERROR_STOP=1", "-c", statement],
  ).trim();

/** A script too long for a command line, on the application database. */
export function psqlScript(namespace: string, script: string): void {
  execFileSync(
    "kubectl",
    [
      ...["-n", namespace, "exec", "-i", primaryPod(namespace), "-c", "postgres", "--"],
      ...["psql", "-U", "postgres", "-d", "beekeepingit", "-q", "-v", "ON_ERROR_STOP=1"],
    ],
    { encoding: "utf8", input: script },
  );
}
