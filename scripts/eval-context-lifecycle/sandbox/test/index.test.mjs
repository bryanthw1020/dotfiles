import test from "node:test";
import assert from "node:assert/strict";
import { sandboxReady } from "../src/index.mjs";

test("sandbox baseline is ready", () => {
  assert.equal(sandboxReady, true);
});
