import { afterEach, expect, it, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider, useQuery } from "@tanstack/react-query";
import { settleQueries } from "./settleQueries";

// Each request starts only once the one before it has been rendered.
function Chain() {
  const first = useQuery({ queryKey: ["first"], queryFn: () => Promise.resolve("first") });
  const second = useQuery({
    queryKey: ["second"],
    queryFn: () => Promise.resolve("second"),
    enabled: first.isSuccess,
  });
  const third = useQuery({
    queryKey: ["third"],
    queryFn: () => Promise.resolve("third"),
    enabled: second.isSuccess,
  });
  return <p>{third.data ?? "loading"}</p>;
}

afterEach(() => {
  vi.unstubAllGlobals();
});

// A mocked request can start and finish between two checks, with its result still on a timer. The
// slowed timers make that happen every time, as it does now and then on a busy machine.
it("waits for every request that an earlier result started", async () => {
  const realSetTimeout = globalThis.setTimeout;
  vi.stubGlobal("setTimeout", (callback: () => void, delay = 0) =>
    realSetTimeout(callback, Math.max(delay, 20)),
  );
  const queryClient = new QueryClient();
  render(
    <QueryClientProvider client={queryClient}>
      <Chain />
    </QueryClientProvider>,
  );

  await settleQueries(queryClient);

  expect(screen.getByText("third")).toBeInTheDocument();
});
