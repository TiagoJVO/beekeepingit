import { act } from "@testing-library/react";
import type { QueryClient } from "@tanstack/react-query";
import { onTestFinished } from "vitest";

/**
 * Wait until every request the rendered tree started has finished and been rendered.
 *
 * Use it right after `render`, before the first `*ByRole` query (#707). `findBy*` and `waitFor`
 * stop after one second of wall-clock time, and that second includes their own work: the first
 * role lookup in a file is slow, so on a busy machine it alone can use up the second. The deadline
 * then fires before the already-resolved mock data is rendered, and the test fails on the loading
 * state. This waits for the requests themselves and has no deadline of its own. A request that
 * never finishes still fails, on the test's own timeout.
 */
export async function settleQueries(queryClient: QueryClient): Promise<void> {
  // Results reach React one timer tick after a request finishes, and a render can start further
  // requests, so stop only after a full tick that both began and ended with nothing in flight.
  let idle = false;
  // A test that timed out is over: do not keep rendering into the next one.
  let testOver = false;
  onTestFinished(() => {
    testOver = true;
  });
  while (!idle && !testOver) {
    const wasIdle = isIdle(queryClient);
    await act(() => new Promise<void>((resolve) => setTimeout(resolve, 0)));
    idle = wasIdle && isIdle(queryClient);
  }
}

function isIdle(queryClient: QueryClient): boolean {
  return queryClient.isFetching() === 0 && queryClient.isMutating() === 0;
}
