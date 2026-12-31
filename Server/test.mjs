import { DatabaseSync } from "node:sqlite";
import { strict as assert } from "node:assert";
import { test } from "node:test";
import { Store, handle } from "./store.mjs";
import { randomBytes } from "node:crypto";
const secret = randomBytes(32).toString("hex");
const db = new DatabaseSync(":memory:");
const query = (text, ...params) => db.prepare(text).all(...params);
const store = new Store(query, (fn) => {
  db.exec("BEGIN IMMEDIATE");
  try {
    const result = fn();
    db.exec("COMMIT");
    return result;
  } catch (e) {
    db.exec("ROLLBACK");
    throw e;
  }
});
async function api(path, token = "", payload = {}, status = 200) {
  const body = JSON.stringify(payload);
  const request = new Request("https://studio.test/" + path, {
    method: "POST",
    body,
    headers: {
      Authorization: "Bearer " + token,
      "Content-Type": "application/json",
      "Content-Length": String(Buffer.byteLength(body)),
    },
  });
  const res = await handle(store, request, secret);
  const result = await res.json();
  assert.equal(res.status, status, JSON.stringify(result));
  return result;
}
test("Only server operator bootstraps the unique owner", async () => {
  await api("setup", "", {}, 403);
  const { code } = await api("setup", secret);
  const joel = await api("activate", "", { code });
  assert.equal(joel.owner, true);
  await api("setup", secret, {}, 409);
  await api("activate", "", { code }, 403);
  const { token } = joel;
  const k = await api("invite", token, { label: "A" });
  const user = await api("activate", "", {
    code: k.code,
    owner: true,
    balance: 500,
  });
  assert.equal(user.owner, false);
  assert.equal(user.balance, 0);
  await api("activate", "", { code: k.code }, 403);
  for (const path of ["invite", "list", "revoke"])
    await api(path, user.token, { owner: true }, 403);
  const event = crypto.randomUUID();
  const cut = { event, action: "cut", project: crypto.randomUUID() };
  await api("reserve", user.token, cut, 402);
  const manual = {
    project: crypto.randomUUID(),
    manual: true,
    assisted: false,
    sources: ["a".repeat(64)],
    output: "b".repeat(64),
    seconds: 5,
  };
  await api("reward", user.token, { ...manual, assisted: true }, 400);
  await api("reward", user.token, { ...manual, manual: false }, 400);
  const pair = await Promise.all([
    api("reward", user.token, manual),
    api("reward", user.token, manual),
  ]);
  assert.equal(pair[1].balance, 1);
  assert.equal(
    (await api("reward", user.token, { ...manual, output: "c".repeat(64) }))
      .balance,
    1,
  );
  assert.equal((await api("reserve", user.token, cut)).balance, 0);
  await api("reserve", user.token, { ...cut, event: crypto.randomUUID() }, 402);
  assert.equal((await api("cancel", user.token, cut)).balance, 1);
  await api("reserve", user.token, cut);
  await api("commit", user.token, cut);
  assert.equal((await api("commit", user.token, cut)).history.length, 2);
  await api("reward", user.token, { ...manual, project: cut.project }, 409);
  await api("reserve", token, cut);
  assert.equal((await api("commit", token, cut)).balance, 0);
  const list = await api("list", token);
  assert(!JSON.stringify(list).includes(k.code));
  await api("revoke", token, { id: user.id });
  await api("me", user.token, {}, 401);
  const other = await api("invite", token);
  await api("revoke", token, {
    id: other.invites?.[0]?.id || (await api("list", token)).invites[0].id,
  });
  await api("activate", "", { code: other.code }, 403);
  assert.equal((await api("me", token)).owner, true);
});
test("Concurrent redemption issues one token", async () => {
  const token = randomBytes(32).toString("hex");
  const hash = (await import("node:crypto"))
    .createHash("sha256")
    .update(token)
    .digest("hex");
  query("UPDATE accounts SET session=? WHERE owner=1", hash);
  const { code } = await api("invite", token);
  const results = await Promise.allSettled([
    api("activate", "", { code }),
    api("activate", "", { code }),
  ]);
  assert.equal(results.filter((x) => x.status === "fulfilled").length, 1);
  assert.equal(query("SELECT * FROM accounts WHERE owner=1").length, 1);
});
